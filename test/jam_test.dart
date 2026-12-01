import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/jam.dart';
import 'package:loop/core/models.dart';

class FakePlayer extends ChangeNotifier implements JamPlayer {
  @override
  List<Track> jamQueue = [];
  @override
  int jamIndex = -1;
  @override
  bool jamPlaying = false;
  @override
  int positionMs = 0;
  @override
  Listenable get changes => this;
  final ops = <String>[];
  void Function(String, Json)? sender;
  bool isMuted = false;

  void changed() => notifyListeners();

  @override
  void run(String op, Json data) {
    ops.add(op);
    if (op == 'add') {
      jamQueue = [...jamQueue, data['track'] as Track];
      changed();
    }
  }

  @override
  void follow(List<Track>? tracks, int index, bool playing, int ms) {
    if (tracks != null) jamQueue = tracks;
    jamIndex = index;
    jamPlaying = playing;
    positionMs = ms;
  }

  @override
  set remote(void Function(String, Json)? send) => sender = send;
  @override
  void mute(bool value) => isMuted = value;
  String? hostName;
  @override
  set localName(String? name) => hostName = name;
}

const a = Track(id: 'p::1', title: 'One', artist: 'A');
const secretFile = Track(
  id: 'local::/data/private/x.mp3',
  title: 'Mine',
  artist: 'Me',
  art: '/data/x.jpg',
);

Future<void> until(bool Function() ok) async {
  for (var i = 0; i < 100 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  expect(ok(), isTrue);
}

void main() {
  test('codes round-trip and reject junk', () {
    for (final ip in ['192.168.1.7', '10.0.0.255', '172.16.254.1']) {
      for (final s in [0, 1, (1 << 28) - 1]) {
        final d = decodeJamCode(encodeJamCode(ip, s).toLowerCase())!;
        expect((d.ip, d.secret), (ip, s));
      }
    }
    expect(decodeJamCode('nope'), isNull);
    expect(decodeJamCode('0000-0000-0000'), isNull);
    expect(isPrivateIp('8.8.8.8'), isFalse);
  });

  test('file paths are never sent or accepted', () {
    final j = shareTrack(secretFile);
    expect('$j'.contains('/data'), isFalse);
    expect(receiveTrack({'id': 'local::/etc/hosts', 'title': 'x'}), isNull);
    expect(receiveTrack({'id': 'p::1', 'title': 'x', 'art': 'file:///x'})!.art, isNull);
    expect(receiveTrack('junk'), isNull);
  });

  test('guest follows, adds songs, obeys control setting, wrong code fails', () async {
    const port = 47699;
    final hp = FakePlayer()
      ..jamQueue = [a, secretFile]
      ..jamIndex = 0
      ..jamPlaying = true
      ..positionMs = 5000;
    final gp = FakePlayer();
    final host = Jam(hp, allowAnyIp: true), guest = Jam(gp, allowAnyIp: true);
    await host.start('Host', ip: '127.0.0.1', port: port);
    expect(host.role, JamRole.host);

    final bad = Jam(FakePlayer(), allowAnyIp: true);
    final real = decodeJamCode(host.code!)!;
    await bad.join(encodeJamCode('127.0.0.1', real.secret ^ 1), 'Bad', port: port);
    expect(bad.role, JamRole.none);
    expect(bad.error, isNotNull);

    await guest.join(host.code!, 'Guest', port: port);
    expect(guest.role, JamRole.guest);
    await until(() => gp.jamQueue.length == 2 && gp.jamPlaying && gp.positionMs >= 5000);
    expect(gp.jamQueue.any((t) => t.isLocal), isFalse);
    await until(() => host.members.length == 2);

    // A guest cannot pretend to be someone else.
    gp.sender!('add', {
      'track': {...const Track(id: 'p::9', title: 'Nine').toJson(), 'by': 'Host'},
    });
    await until(() => gp.jamQueue.any((t) => t.id == 'p::9'));

    expect(gp.jamQueue.firstWhere((t) => t.id == 'p::9').by, 'Guest');
    expect(hp.jamQueue.firstWhere((t) => t.id == 'p::9').by, 'Guest');
    expect(gp.jamQueue.first.by, 'Host');
    expect(host.addedBy(hp.jamQueue.first), 'Host');
    expect(hp.hostName, 'Host');
    gp.sender!('pause', {});
    await until(() => hp.ops.contains('pause'));
    host.setGuestsControl(false);
    gp.sender!('next', {});
    gp.sender!('format-disk', {});
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(hp.ops, isNot(contains('next')));
    expect(hp.ops, isNot(contains('format-disk')));

    guest.setMuted(true);
    expect(gp.isMuted, isTrue);
    await host.leave();
    await until(() => guest.role == JamRole.none);
    expect(gp.sender, isNull);
    expect(gp.isMuted, isFalse);
  });

  test('browser pages cannot connect', () async {
    final host = Jam(FakePlayer(), allowAnyIp: true);
    await host.start('Host', ip: '127.0.0.1', port: 47698);
    await expectLater(
      WebSocket.connect('ws://127.0.0.1:47698/jam', headers: {'origin': 'https://x.example'}),
      throwsA(isA<WebSocketException>()),
    );
    await host.leave();
  });
}
