// Downloads over a real HTTP server on this computer: real sockets, real
// bytes, real files. The server stands in for a source that allows
// downloads; the plugin's answer is the link to it.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/device.dart';
import 'package:loop/core/downloads.dart';
import 'package:loop/core/library.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/plugins.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A short WAV file: a real, playable sound.
Uint8List wav({int seconds = 2, int rate = 22050}) {
  final samples = seconds * rate;
  final b = ByteData(44 + samples * 2);
  void text(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  b.setUint32(4, 36 + samples * 2, Endian.little);
  text(8, 'WAVE');
  text(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  text(36, 'data');
  b.setUint32(40, samples * 2, Endian.little);
  for (var i = 0; i < samples; i++) {
    b.setInt16(44 + i * 2, (sin(i * 2 * pi * 440 / rate) * 8000).round(), Endian.little);
  }
  return b.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const source = 'content-resolver.t.allowed', other = 'content-resolver.t.streams';
  final song = wav();
  late HttpServer server;
  late Directory dir;
  late PluginManager plugins;
  final ranges = <String?>[];
  var slow = false;

  setUpAll(() async {
    // The test binding answers every request with 400; this test needs the network stack.
    HttpOverrides.global = null;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final res = req.response;
      switch (req.uri.path) {
        case '/song.wav':
          final range = req.headers.value('range');
          ranges.add(range);
          var from = 0, to = song.length - 1;
          if (range != null) {
            final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range)!;
            from = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) to = min(int.parse(m.group(2)!), song.length - 1);
            res.statusCode = 206;
            res.headers.set('content-range', 'bytes $from-$to/${song.length}');
          }
          res.headers.contentType = ContentType('audio', 'wav');
          res.contentLength = to + 1 - from;
          for (var at = from; at <= to; at += 8192) {
            res.add(song.sublist(at, min(at + 8192, to + 1)));
            if (slow) {
              await res.flush();
              await Future<void>.delayed(const Duration(milliseconds: 15));
            }
          }
        case '/page':
          res.headers.contentType = ContentType.html;
          res.write('<html><body>Sign in</body></html>');
        case '/sneaky':
          res.headers.contentType = ContentType.binary;
          res.write('<!doctype html><html>not audio</html>');
        default:
          res.statusCode = 404;
      }
      await res.close();
    });
  });

  tearDownAll(() => server.close(force: true));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    Device.freeBytes = () async => 10 << 30;
    dir = await Directory.systemTemp.createTemp('loop_http');
    plugins = PluginManager()
      ..loaded[source] = 'content-resolver'
      ..loaded[other] = 'content-resolver'
      ..caps[source] = const SourceCaps(downloadLinks: true)
      ..caps[other] = const SourceCaps(download: false, offlineCache: false);
    ranges.clear();
    slow = false;
  });

  tearDown(() => dir.delete(recursive: true));

  String url(String path) => 'http://${server.address.host}:${server.port}$path';

  Future<DownloadManager> manager(String path, {int piece = 4 << 20}) async {
    final m = DownloadManager(
      plugins,
      Library(),
      // What the plugin's get-downloads answer resolves to.
      resolve: (t) async => StreamLink(t.source, url(path), const {}, 'wav'),
      pieceBytes: piece,
    );
    await m.init(dir);
    return m;
  }

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  const t = Track(id: '$source::1', title: 'Tone', artist: 'Test', durationMs: 2000);

  test('saves a real file, which is there after a restart', () async {
    final m = await manager('/song.wav');
    expect(m.download(t), isNull);
    await until(() => m.isDownloaded(t));
    final file = m.fileFor(t)!;
    expect(file, endsWith('.wav'));
    expect(await File(file).readAsBytes(), song);
    expect(m.itemOf(t)!.total, song.length);

    // Another launch: nothing is asked of the network to find the file.
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final after = DownloadManager(plugins, Library());
    await after.init(dir);
    expect(after.fileFor(t), file);
    expect(after.done.single.state, DownloadState.done);
    expect(await File(after.fileFor(t)!).readAsBytes(), song);
  });

  test('pauses, then resumes where it stopped', () async {
    slow = true;
    final m = await manager('/song.wav');
    m.download(t);
    await until(() => (m.itemOf(t)?.received ?? 0) > 20000);
    m.pause(t.id);
    expect(m.itemOf(t)!.state, DownloadState.paused);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final part = File('${dir.path}/downloads/${downloadName(t.id)}.part');
    final kept = await part.length();
    expect(kept, inExclusiveRange(0, song.length));

    m.retry(t.id);
    await until(() => m.isDownloaded(t));
    expect(ranges.where((r) => r!.startsWith('bytes=$kept-')), isNotEmpty);
    expect(await File(m.fileFor(t)!).readAsBytes(), song);
  });

  test('a web page or a playlist is never saved as a song', () async {
    for (final path in ['/page', '/sneaky', '/live.m3u8']) {
      final m = await manager(path);
      m.download(t);
      await until(() => m.itemOf(t)?.state == DownloadState.failed);
      final d = m.itemOf(t)!;
      expect(d.state, DownloadState.failed, reason: path);
      expect(d.error, anyOf(notAudio, notAFile), reason: path);
      expect(m.fileFor(t), isNull);
      await m.remove(t.id);
    }
  });

  test('a song from a source that opts out can be saved from one that allows it', () async {
    const wanted = Track(id: '$other::9', title: 'Tone', artist: 'Test', durationMs: 2100);
    final m = await manager('/song.wav');
    expect(m.support(wanted), DownloadSupport.notOffered);
    // A different song is refused even when asked for.
    expect(
      m.download(
        wanted,
        from: const Track(id: '$source::2', title: 'Other', artist: 'Test'),
      ),
      'That is not the same song',
    );
    expect(m.download(wanted, from: t), isNull);
    await until(() => m.isDownloaded(wanted));
    // The streaming-only song now plays from the saved file.
    expect(m.fileFor(wanted), m.fileFor(t));
    expect(await File(m.fileFor(wanted)!).readAsBytes(), song);
    expect(m.itemOf(wanted)!.replaces, wanted.id);
  });

  test('a song larger than one piece arrives in several ranges', () async {
    ranges.clear();
    final m = await manager('/song.wav', piece: 10000);
    m.download(t);
    await until(() => m.isDownloaded(t));
    expect(await File(m.fileFor(t)!).readAsBytes(), song);
    expect(ranges.length, (song.length / 10000).ceil());
    expect(ranges.first, 'bytes=0-9999');
    expect(ranges[1], 'bytes=10000-19999');
    await m.remove(t.id);
  });

  test('cancel deletes what was saved', () async {
    slow = true;
    final m = await manager('/song.wav');
    m.download(t);
    await until(() => (m.itemOf(t)?.received ?? 0) > 10000);
    await m.cancel(t.id);
    expect(m.itemOf(t), isNull);
    expect(
      dir.listSync(recursive: true).whereType<File>().where((f) => f.path.contains('.part')),
      isEmpty,
    );
  });
}
