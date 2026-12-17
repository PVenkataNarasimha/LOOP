import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/pc_link.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Records what the PC asked the phone to do.
class FakePlayer implements PcPlayer {
  final ops = <String>[];
  final bump = ValueNotifier(0);
  List<Track> queue = [
    for (var i = 0; i < 3; i++)
      Track(id: 'a.b::$i', title: 'Song $i', artist: 'Artist', durationMs: 200000),
  ];
  int index = 1;
  bool playing = true;
  int pos = 42000;
  (List<Track>, int, int)? resumed;

  @override
  List<Track> get jamQueue => queue;
  @override
  int get jamIndex => index;
  @override
  bool get jamPlaying => playing;
  @override
  int get positionMs => pos;
  @override
  Listenable get changes => bump;
  @override
  void run(String op, Json data) {
    ops.add(data.isEmpty ? op : '$op ${data.values.first}');
    if (op == 'pause') playing = false;
    if (op == 'play') playing = true;
    bump.value++;
  }

  @override
  Future<void> pause() async {
    playing = false;
    bump.value++;
  }

  @override
  Future<void> resume(List<Track> tracks, int index, int ms) async {
    resumed = (tracks, index, ms);
    queue = tracks;
    this.index = index;
    playing = true;
    bump.value++;
  }
}

/// The phone's liked songs and playlists.
class FakeLibrary extends ChangeNotifier implements PcLibrary {
  @override
  List<Track> liked = [const Track(id: 'a.b::9', title: 'Loved', artist: 'Artist')];
  @override
  List<Track> recent = [];
  @override
  List<Track> get mostPlayed => const [];
  @override
  PcStats? get stats => null;
  @override
  List<Playlist> playlists = [
    Playlist('p1', 'Road trip', [const Track(id: 'a.b::7', title: 'Drive', artist: 'Artist')]),
  ];
  @override
  bool isLiked(Track t) => liked.any((x) => x.id == t.id);
  @override
  void toggleLike(Track t) {
    isLiked(t) ? liked.removeWhere((x) => x.id == t.id) : liked.insert(0, t);
    notifyListeners();
  }
}

Future<void> until(bool Function() ok, {int seconds = 10}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (!ok()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reads only real LOOP for Windows codes', () {
    final key = 'ab' * 32;
    final pc = PairedPc.fromQr(
      'loop://pair?v=1&pc=0123456789abcdef&name=Desk%20PC&key=$key&ip=192.168.1.20&port=47631',
    )!;
    expect(pc.id, '0123456789abcdef');
    expect(pc.name, 'Desk PC');
    expect(pc.ip, '192.168.1.20');
    expect(PairedPc.fromQr('https://example.com'), isNull);
    expect(PairedPc.fromQr('loop://pair?pc=xyz&key=$key'), isNull);
    expect(PairedPc.fromQr('loop://pair?pc=0123456789abcdef&key=short'), isNull);
    // A bad address is dropped; the phone then finds the PC by asking.
    expect(PairedPc.fromQr('loop://pair?pc=0123456789abcdef&key=$key&ip=evil.com')!.ip, '');
  });

  test('proof is HMAC-SHA256 of the challenge', () {
    // RFC 4231 test case 2 style check: same inputs, same proof; other key differs.
    final p = pcProof('0b' * 32, 'abc');
    expect(p, hasLength(64));
    expect(p, pcProof('0b' * 32, 'abc'));
    expect(p, isNot(pcProof('0c' * 32, 'abc')));
  });

  // The real LOOP for Windows program, without its window:
  //   cd desktop && cargo build
  //   LOOP_DESKTOP=desktop/target/x86_64-pc-windows-msvc/debug/loop-desktop.exe \
  //   LOOP_BEX=D:/Projects/MUSIC/tools/cache/bex13 flutter test test/pc_link_test.dart
  final exe = Platform.environment['LOOP_DESKTOP'];
  // LOOP_PORT and LOOP_FIND_PORT let the test run beside a LOOP already running.
  final findPort = int.tryParse(Platform.environment['LOOP_FIND_PORT'] ?? '') ?? pcFindPort;
  test(
    'phone and the real PC program pair, sync, control and hand over',
    () async {
      SharedPreferences.setMockInitialValues({});
      final home = await Directory.systemTemp.createTemp('loop-pc-');
      final pc = await Process.start(exe!, ['--headless'], environment: {'LOOP_HOME': home.path});
      final lines = pc.stdout.transform(utf8.decoder).transform(const LineSplitter());
      final replies = StreamIterator(lines);
      Future<Map<String, dynamic>> ask(String cmd) async {
        if (cmd.isNotEmpty) pc.stdin.writeln(cmd);
        await replies.moveNext().timeout(const Duration(seconds: 60));
        return jsonDecode(replies.current) as Map<String, dynamic>;
      }

      final phone = FakePlayer();
      final lib = FakeLibrary();
      final link = PcLink(phone, library: lib, findPort: findPort);
      try {
        final pair = (await ask(''))['pair'] as String;
        await link.init(phoneName: 'Test phone');

        // Pairing with the QR code connects at once.
        expect(await link.pair(pair), isNull);
        expect(link.connected, isNotNull);

        // The PC shows what the phone plays.
        Map<String, dynamic> view = {};
        for (var i = 0; i < 30 && view['title'] != 'Song 1'; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          view = await ask('view');
        }
        expect(view['title'], 'Song 1');
        expect(view['phone'], 'Test phone');
        expect(view['playing'], isTrue);
        expect(view['next'], 1);

        // The phone's library shows on the PC.
        for (var i = 0; i < 30 && view['playlists'] != 1; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          view = await ask('view');
        }
        expect(view['liked'], 1);
        expect(view['playlists'], 1);

        // Liking on the PC likes on the phone, and the PC shows it at once.
        await ask('like');
        await until(() => lib.isLiked(phone.queue[1]));
        expect((await ask('view'))['liked'], 2);

        // Playing a list from the PC plays it on the phone, which plays now.
        await ask('play_liked 1');
        await until(() => phone.resumed != null);
        expect(phone.resumed!.$1[phone.resumed!.$2].title, 'Loved');
        phone
          ..resumed = null
          ..queue = [
            for (var i = 0; i < 3; i++)
              Track(id: 'a.b::$i', title: 'Song $i', artist: 'Artist', durationMs: 200000),
          ]
          ..index = 1;
        phone.bump.value++;
        view = {};
        for (var i = 0; i < 40 && view['title'] != 'Song 1'; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          view = await ask('view');
        }
        expect(view['title'], 'Song 1');
        phone.ops.clear();

        // Buttons on the PC control the phone.
        await ask('toggle');
        await ask('next');
        await ask('seek 90000');
        // The PC shows a pressed button at once, before the phone answers.
        expect((await ask('jump 2'))['ok'], isTrue);
        expect((await ask('view'))['title'], 'Song 2');
        await until(() => phone.ops.length >= 4);
        expect(phone.ops, ['pause', 'next', 'seek 90000', 'jump 2']);

        // A phone that knows the PC but not its address finds it over UDP.
        await link.forget(link.pcs.first);
        final noAddress = PairedPc.fromQr(pair.replaceAll(RegExp(r'ip=[0-9.]+'), 'ip='))!;
        expect(noAddress.ip, '');
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('pc.paired', jsonEncode([noAddress.toJson()]));
        final again = PcLink(phone, library: lib, findPort: findPort);
        await again.init(phoneName: 'Test phone');
        await until(() => again.connected != null);
        link.dispose();

        // Moving the music to the PC and back needs real music sources.
        final bex = Platform.environment['LOOP_BEX'];
        if (bex == null) return;
        phone
          ..queue = [
            const Track(
              id: 'match::Arijit Singh|Tum Hi Ho',
              title: 'Tum Hi Ho',
              artist: 'Arijit Singh',
              durationMs: 262000,
            ),
            const Track(
              id: 'match::Arijit Singh|Channa Mereya',
              title: 'Channa Mereya',
              artist: 'Arijit Singh',
            ),
          ]
          ..index = 0
          ..playing = true
          ..pos = 30000;
        phone.bump.value++;
        expect((await ask('install $bex'))['installed'], greaterThan(0));
        await ask('volume 0');
        await ask('take');
        // The phone keeps playing while the PC fetches the song...
        await Future<void>.delayed(const Duration(milliseconds: 300));
        expect(phone.playing, isTrue, reason: 'the phone stops only once the PC plays');
        // ...and pauses once the PC says its audio started.
        await until(() => !phone.playing, seconds: 40);
        view = await ask('view');
        expect(view['here'], isTrue, reason: '$view');
        expect(view['loading'], isFalse, reason: 'paused before the PC started: $view');
        for (var i = 0; i < 60 && !(view['here'] == true && view['playing'] == true); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          view = await ask('view');
        }
        expect(view['here'], isTrue, reason: '$view');
        expect(view['playing'], isTrue, reason: '$view');
        expect(view['title'], 'Tum Hi Ho');
        expect(view['pos'] as int, greaterThanOrEqualTo(29000));

        // The phone sees it playing on the PC.
        await until(() => again.pcNow?.track?.title == 'Tum Hi Ho' && again.pcNow!.playing);

        // "Play on this phone" brings it back from where the PC is.
        again.bringHere();
        await until(() => phone.resumed != null);
        final (tracks, index, ms) = phone.resumed!;
        expect(tracks.first.title, 'Tum Hi Ho');
        expect(index, 0);
        expect(ms, greaterThanOrEqualTo(30000));
        // The PC stops once the phone confirms its audio started.
        for (var i = 0; i < 20 && view['here'] != false; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          view = await ask('view');
        }
        expect(view['here'], isFalse, reason: '$view');

        // The phone's own "Play on PC" button: the same handover, PC first.
        phone
          ..playing = true
          ..pos = 40000;
        phone.bump.value++;
        again.sendToPc();
        await until(() => !phone.playing, seconds: 40);
        view = await ask('view');
        expect(view['here'], isTrue, reason: '$view');
        expect(view['title'], 'Tum Hi Ho');
        again.dispose();
      } finally {
        pc.stdin.writeln('quit');
        await pc.exitCode.timeout(
          const Duration(seconds: 5),
          onTimeout: () {
            pc.kill();
            return -1;
          },
        );
        await home.delete(recursive: true);
      }
    },
    skip: exe == null ? 'Set LOOP_DESKTOP to the built loop-desktop.exe' : false,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
