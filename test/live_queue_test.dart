// Prints the songs LOOP would queue, before and after 0.5.1, from real
// sources. Skipped unless LOOP_NATIVE and LOOP_BEX are set: see
// live_plugins_test.dart. Use native/target/release: plugins run about seven
// times slower in a debug build, which makes requests time out.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/library.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/plugins.dart';
import 'package:loop/core/recommend.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final native = Platform.environment['LOOP_NATIVE'];
  final bex = Platform.environment['LOOP_BEX'];
  final skip = native == null || bex == null ? 'Set LOOP_NATIVE and LOOP_BEX to run' : null;
  TestWidgetsFlutterBinding.ensureInitialized();

  // The song playing, then the two heard before it.
  const sittings = {
    'Telugu': ['Samajavaragamana Sid Sriram', 'Inkem Inkem Inkem Kaavaale', 'Butta Bomma'],
    'Hindi': ['Kesariya Arijit Singh', 'Tum Hi Ho', 'Raataan Lambiyan'],
    'Snowman': ['Sia Snowman'],
    'English': ['Blinding Lights The Weeknd', 'Levitating Dua Lipa', 'As It Was Harry Styles'],
  };

  test(
    'old and new queues from the same songs',
    () async {
      SharedPreferences.setMockInitialValues({});
      HttpOverrides.global = null;
      final home = await Directory.systemTemp.createTemp('loop_queue');
      addTearDown(() => home.delete(recursive: true));
      final plugins = PluginManager();
      await plugins.prepare(home: home);
      for (final f in Directory(bex!).listSync().whereType<File>()) {
        if (f.path.endsWith('.bex')) await plugins.installFile(f.path);
      }
      final out = StringBuffer();
      for (final source in plugins.ofType('content-resolver')) {
        for (final MapEntry(key: name, value: queries) in sittings.entries) {
          final heard = <Track>[];
          for (final q in queries) {
            final r = await plugins.searchOne(source, q, 'Track');
            if (r.items.map((e) => e.track).nonNulls.firstOrNull case final t?) heard.add(t);
          }
          out.writeln('\n== $source, $name: ${heard.map(_line).join(' <- ')}');
          if (heard.isEmpty) continue;
          final library = Library();
          for (final (i, t) in heard.indexed) {
            library.plays[t.id] = PlayCount(
              t,
              3,
              DateTime.now().subtract(Duration(minutes: 4 * i)),
            );
          }
          final recommender = Recommender(plugins, library);
          await recommender.init();
          final clock = Stopwatch()..start();
          final old = recommender.taste().rank(
            await plugins.radio(heard.first, want: 40),
            seed: heard.first,
            exclude: {songKey(heard.first)},
            take: 10,
          );
          final oldMs = clock.elapsedMilliseconds;
          clock.reset();
          final now = await recommender.nextFor(heard.first, [heard.first]);
          final nowMs = clock.elapsedMilliseconds;
          void show(String title, List<Track> list, int ms) {
            final artists = {for (final t in list) mainArtist(t)}.length;
            final fresh = list.where((t) => !recommender.taste().knows(t)).length;
            out.writeln('-- $title: ${list.length} songs, $artists artists, $fresh new, $ms ms');
            for (final t in list) {
              out.writeln('   ${_line(t)}');
            }
          }

          for (final h in heard.skip(1)) {
            final hint = await plugins.radio(h, want: 20, quick: true);
            final from = {for (final t in hint) songKey(t)};
            final used = now.where((t) => from.contains(songKey(t))).length;
            out.writeln('   like "${h.title}": ${hint.length} found, $used in the new queue');
          }
          show('old', old, oldMs);
          show('new', now, nowMs);
          expect({for (final t in now) songKey(t)}.length, now.length);
          expect(now.map(songKey), isNot(contains(songKey(heard.first))));
        }
      }
      // ignore: avoid_print
      print(out);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 8)),
  );
}

String _line(Track t) => '${t.title} / ${t.artist}';
