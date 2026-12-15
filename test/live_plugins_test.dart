// Runs the real plugin host and real .bex plugins on a computer. Skipped
// unless both are given, because it uses the network:
//
//   LOOP_NATIVE=native/target/debug/loop_native.dll \
//   LOOP_BEX=path/to/folder/with/bex/files flutter test test/live_plugins_test.dart
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/device.dart';
import 'package:loop/core/downloads.dart';
import 'package:loop/core/library.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/plugins.dart';
import 'package:loop/ui/search.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final native = Platform.environment['LOOP_NATIVE'];
  final bex = Platform.environment['LOOP_BEX'];
  final skip = native == null || bex == null ? 'Set LOOP_NATIVE and LOOP_BEX to run' : null;
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'every installed plugin streams and downloads songs',
    () async {
      SharedPreferences.setMockInitialValues({});
      HttpOverrides.global = null; // Real network: this test downloads real songs.
      Device.freeBytes = () async => 10 << 30;
      final home = await Directory.systemTemp.createTemp('loop_live');
      addTearDown(() => home.delete(recursive: true));
      final plugins = PluginManager();
      await plugins.prepare(home: home);
      for (final f in Directory(bex!).listSync().whereType<File>()) {
        if (f.path.endsWith('.bex')) await plugins.installFile(f.path);
      }
      final sources = plugins.ofType('content-resolver');
      expect(sources, isNotEmpty);

      final library = Library();
      final downloads = DownloadManager(plugins, library);
      await downloads.init(Directory('${home.path}/app'));

      final answers = <List<Entry>>[];
      for (final id in sources) {
        // Plugins made before downloads existed can still download: LOOP
        // saves the same audio the plugin plays.
        expect(plugins.capsOf(id).downloadLinks, isFalse, reason: id);
        expect(plugins.capsOf(id).canDownload, isTrue, reason: id);

        final r = await plugins.searchOne(id, 'Daft Punk One More Time', 'Track');
        expect(r.error, isNull, reason: id);
        expect(r.items, isNotEmpty, reason: id);
        answers.add(r.items);
        final t = r.items.firstWhere((e) => e.track != null).track!;
        expect(t.source, id);

        // Streaming works as before.
        final s = await plugins.stream(t);
        expect(isHttpUrl(s.url), isTrue, reason: id);

        // And the song downloads: through the same plugin, or, when that
        // source's server refuses, the same song from another source.
        final link = await plugins.downloadLink(t);
        expect(isPlaylistLink(link.url, link.format), isFalse, reason: id);
        expect(downloads.support(t), DownloadSupport.allowed);
        expect(downloads.download(t), isNull);
        final clock = Stopwatch()..start();
        bool busy() {
          final d = downloads.itemOf(t);
          return d == null || d.active;
        }

        while (busy() && clock.elapsed < const Duration(minutes: 4)) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        final d = downloads.itemOf(t)!;
        expect(d.state, DownloadState.done, reason: '$id: ${d.error}');
        final file = File(downloads.fileFor(t)!);
        expect(await file.length(), greaterThan(500 * 1024), reason: id);
        final via = d.track.source == id ? 'itself' : plugins.nameOf(d.track.source);
        // ignore: avoid_print
        print(
          '$id: ${r.items.length} results, streams ${Uri.parse(s.url).host}, '
          'downloaded ${sizeLabel(d.received)} via $via in ${clock.elapsed.inSeconds} s '
          '(${file.path.split('.').last})',
        );
      }

      // All sources together: each source takes turns, duplicates shown once.
      final merged = mergeResults(answers);
      final total = answers.fold(0, (n, l) => n + l.length);
      expect(merged.length, lessThanOrEqualTo(total));
      final keys = [for (final e in merged) ?e.track].map(songKey).toList();
      expect(keys.toSet().length, keys.length);
      // ignore: avoid_print
      print('all sources: $total results, ${merged.length} after removing repeats');
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
