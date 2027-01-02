import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/backup.dart';
import 'package:loop/core/downloads.dart';
import 'package:loop/core/recommend.dart';
import 'package:loop/core/smart.dart';
import 'package:loop/core/equalizer.dart';
import 'package:loop/core/jam.dart';
import 'package:loop/core/pc_link.dart';
import 'package:loop/core/library.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/player.dart';
import 'package:loop/core/plugins.dart';
import 'package:loop/main.dart';
import 'package:loop/core/plugin_repo.dart';
import 'package:loop/ui/backup_page.dart';
import 'package:loop/ui/glass.dart';
import 'package:loop/ui/home.dart';
import 'package:loop/ui/nav_bar.dart';
import 'package:loop/ui/now_playing.dart';
import 'package:loop/ui/search.dart';
import 'package:loop/ui/settings.dart';
import 'package:loop/ui/star.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const portrait = Size(393, 873), landscape = Size(873, 393);
final shots = Platform.environment['LOOP_SHOTS'];

Future<void> size(WidgetTester t, Size s) async {
  t.view.physicalSize = s * 2;
  t.view.devicePixelRatio = 2;
  t.view.padding = s.width > s.height
      ? const FakeViewPadding(left: 80, bottom: 40)
      : const FakeViewPadding(top: 90, bottom: 48);
  await t.pump();
  await t.pump(const Duration(milliseconds: 700));
}

Future<void> shot(WidgetTester t, String name) async {
  expect(t.takeException(), isNull, reason: name);
  if (shots != null) {
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('$shots/$name.png'));
  }
}

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 4; i++) {
    await t.pump(const Duration(milliseconds: 250));
  }
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'backdrop': 'still'});
    final fonts = Platform.environment['LOOP_FONTS'];
    if (fonts != null) {
      for (final (family, file) in [
        ('Roboto', 'Roboto-Regular.ttf'),
        ('MaterialIcons', 'MaterialIcons-Regular.otf'),
      ]) {
        final data = File('$fonts/$file').readAsBytesSync();
        await (FontLoader(family)..addFont(Future.value(ByteData.sublistView(data)))).load();
      }
    }
    plugins = PluginManager();
    try {
      await plugins.init();
    } catch (_) {
      // No native library or storage in tests.
    }
    const p = PluginInfo(
      'content-resolver.t.one',
      'One',
      'content-resolver',
      '1',
      'Plays music',
      'https://x.example/1.bex',
    );
    plugins.repos = [
      const PluginRepo('https://x.example/r.json', 'Test repo', 'For tests', '2026-12-01', [p]),
    ];
    plugins.installed[p.id] = p;
    library = Library()
      ..queries = ['daft punk', 'sia']
      ..searched = [const Track(id: 'p::s', title: 'Searched song', artist: 'Someone')]
      ..playlists = [
        Playlist('1', 'Road trip with a very long playlist name', []),
        Playlist('2', 'Focus', []),
      ]
      ..recent = [
        for (var i = 1; i < 8; i++)
          Track(id: 'p::$i', title: 'Song number $i', artist: 'Artist $i'),
      ];
    player = LoopPlayer(plugins, library);
    jam = Jam(player);
    pcLink = PcLink(player);
    equalizer = EqualizerSettings(player.equalizer);
    downloads = DownloadManager(plugins, library);
    await downloads.init(await Directory.systemTemp.createTemp('loop_test'));
    smart = SmartDownloads(downloads, library);
    recommender = Recommender(plugins, library);
    await Future.wait([smart.init(), recommender.init()]);
    await look.init();
  });

  testWidgets('every tab fits in both orientations and keeps its place', (t) async {
    addTearDown(t.view.reset);
    await t.pumpWidget(const LoopApp());
    player.tracks.value = library.recent;
    player.index = 0;
    player.current.value = library.recent.first;
    for (final (name, s) in [('portrait', portrait), ('landscape', landscape)]) {
      await size(t, s);
      expect(find.byType(LoopNavRail), name == 'landscape' ? findsOneWidget : findsNothing);
      for (final (i, icon) in [
        Icons.home_rounded,
        Icons.search_rounded,
        Icons.library_music_rounded,
        Icons.settings_rounded,
      ].indexed) {
        final bar = find.byType(name == 'landscape' ? LoopNavRail : LoopNavBar);
        await t.tap(find.descendant(of: bar, matching: find.byIcon(icon)));
        await t.pump();
        await t.pump(const Duration(milliseconds: 600));
        await shot(t, '$name-$i');
        // A song is playing and there is history, yet neither section shows.
        expect(find.textContaining('Continue listening', skipOffstage: false), findsNothing);
        expect(find.textContaining('Jump back in', skipOffstage: false), findsNothing);
      }
    }
    // Search: one field, a source selector, and filters kept in a sheet.
    await size(t, portrait);
    await t.tap(
      find.descendant(of: find.byType(LoopNavBar), matching: find.byIcon(Icons.search_rounded)),
    );
    await settle(t);
    final search = find.byType(SearchScreen);
    expect(find.descendant(of: search, matching: find.byType(TextField)), findsOneWidget);
    expect(find.descendant(of: search, matching: find.byType(ChoiceChip)), findsNothing);
    expect(find.byTooltip('Where to search'), findsOneWidget);
    await t.tap(find.byTooltip('Filters'));
    await settle(t);
    expect(find.text('Only songs I can download'), findsOneWidget);
    await shot(t, 'search-filters');
    await t.tapAt(const Offset(20, 40));
    await settle(t);
    await t.tap(
      find.descendant(of: find.byType(LoopNavBar), matching: find.byIcon(Icons.settings_rounded)),
    );
    await settle(t);
    final list = find
        .descendant(of: find.byType(SettingsScreen), matching: find.byType(Scrollable))
        .first;
    for (final (name, s) in [('landscape', landscape), ('portrait', portrait)]) {
      await size(t, s);
      for (final label in [
        'Plugins',
        'Search sources',
        'Playback',
        'Colours',
        'Home',
        'Audio quality',
        'Recommendations',
        'Downloads',
        'Smart downloads',
        'Performance',
        'Backup and restore',
        'Storage and privacy',
        'Updates',
      ]) {
        final row = find.widgetWithText(ListTile, label);
        await t.scrollUntilVisible(row, 160, scrollable: list);
        await Scrollable.ensureVisible(t.element(row), alignment: 0.3);
        await settle(t);
        await t.tap(row);
        await settle(t);
        expect(find.byType(SettingsPage), findsOneWidget, reason: label);
        await shot(t, 'settings-$label-$name');
        if (label == 'Plugins') {
          await t.tap(find.text('Store'));
          await settle(t);
          await shot(t, 'store-$name');
          await t.tap(find.textContaining('Test repo'));
          await settle(t);
          await shot(t, 'repo-$name');
          await t.tap(find.byType(BackButton).last);
          await settle(t);
        }
        await t.tap(find.byType(BackButton).last);
        await settle(t);
        await t.drag(list, const Offset(0, 3000));
        await settle(t);
      }
    }
    await size(t, portrait);
    await t.tap(
      find.descendant(of: find.byType(LoopNavBar), matching: find.byIcon(Icons.home_rounded)),
    );
    await settle(t);
    for (final f in ['Playlists', 'Recents', 'For you', 'Charts']) {
      await t.ensureVisible(find.widgetWithText(FilterPill, f));
      await settle(t);
      await t.tap(find.widgetWithText(FilterPill, f));
      await settle(t);
      await shot(t, 'home-$f');
    }
    openNowPlaying(t.element(find.byType(Shell)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 700));
    await size(t, portrait);
    await shot(t, 'player-portrait');
    await size(t, landscape);
    await shot(t, 'player-landscape');
    await size(t, const Size(320, 640));
    await shot(t, 'player-small');
    await size(t, const Size(430, 932));
    await shot(t, 'player-large');
    for (final (name, sz) in [
      ('portrait', portrait),
      ('landscape', landscape),
      ('small', const Size(320, 640)),
      ('large', const Size(430, 932)),
    ]) {
      await size(t, sz);
      RestoreChoice? picked;
      glassSheet<RestoreChoice>(
        t.element(find.byType(NowPlaying)),
        RestoreSheet(Backup(created: '2026-12-01', liked: library.recent)),
      ).then((c) => picked = c);
      await settle(t);
      await shot(t, 'restore-$name');
      final go = find.widgetWithText(FilledButton, 'Restore');
      await t.ensureVisible(go);
      await settle(t);
      await t.tap(go);
      await settle(t);
      expect(picked, (music: true, look: true, plugins: true));

      await size(t, sz);
      player.sleepFor(const Duration(minutes: 20));
      await settle(t);
      Future<void> tapButton(String label) async {
        // Sleep and LAN moved into More; Lyrics and Queue stay on the panel.
        final inMore = {'Sleep': 'Sleep timer', 'LAN': 'Listen together on LAN'}[label];
        final b = find.widgetWithText(ActionPill, inMore == null ? label : 'More');
        await t.ensureVisible(b);
        await settle(t);
        await t.tap(b);
        await settle(t);
        if (inMore != null) {
          await t.tap(find.text(inMore));
          await settle(t);
        }
      }

      player.sleepFor(Duration.zero);
      await settle(t);
      await tapButton('Sleep');
      await shot(t, 'sleep-$name');
      await t.tap(find.text('1 hour'));
      await settle(t);
      expect(player.sleepAt.value, isNotNull);
      player.sleepFor(Duration.zero);
      await settle(t);

      jam
        ..role = JamRole.host
        ..code = 'ABCD-EFGH-JKMN'
        ..members = ['Me (host)', 'Sam'];
      player.tracks.value = [
        library.recent[0],
        library.recent[1].addedBy('Sam'),
        library.recent[2].addedBy('Me'),
      ];
      await settle(t);
      await tapButton('Queue');
      expect(find.text('Added by Sam'), findsOneWidget);
      await shot(t, 'queue-$name');
      await t.tap(find.text('Add songs'));
      await settle(t);
      expect(find.byType(SearchScreen), findsWidgets);
      await shot(t, 'add-$name');
      await t.tap(find.byType(BackButton).last);
      await settle(t);
      Navigator.of(t.element(find.byType(QueueList))).pop();
      await settle(t);
      jam.role = JamRole.none;
      await t.pump();
      await tapButton('LAN');
      await shot(t, 'lan-idle-$name');
      jam.role = JamRole.host;
      player.tracks.value = List.of(player.tracks.value);
      await settle(t);
      await shot(t, 'lan-$name');
      jam.role = JamRole.none;
      await t.tap(find.byType(BackButton).last);
      await settle(t);
    }
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 50));
  });

  testWidgets('the star popup waits for the main screen and fits both ways', (t) async {
    addTearDown(t.view.reset);
    final song = library.recent.first;
    await size(t, portrait);
    await t.pumpWidget(const LoopApp());
    await t.pump(const Duration(seconds: 6));
    expect(find.byType(StarSheet), findsNothing, reason: 'nothing played yet');
    await t.pumpWidget(const SizedBox());

    final before = library.recent;
    for (var i = 0; i < starAfter; i++) {
      library.addPlay(song);
    }
    await t.pumpWidget(const LoopApp());
    await t.pump();
    // Another sheet is open: LOOP does not ask over it.
    final nav = Navigator.of(t.element(find.byType(Shell)), rootNavigator: true);
    glassSheet<void>(nav.context, const Text('other sheet'));
    await t.pump(const Duration(seconds: 6));
    await settle(t);
    expect(find.byType(StarSheet), findsNothing);
    nav.pop();
    await settle(t);
    await t.pumpWidget(const SizedBox());

    await t.pumpWidget(const LoopApp());
    await t.pump(const Duration(seconds: 6));
    await settle(t);
    expect(find.byType(StarSheet), findsOneWidget);
    await shot(t, 'star-portrait');
    await size(t, landscape);
    await shot(t, 'star-landscape');
    Navigator.of(t.element(find.byType(StarSheet))).pop();
    await settle(t);
    await t.pumpWidget(const SizedBox());
    library.plays.clear();
    library.recent = before;
    await t.pump(const Duration(seconds: 5));
  });

  testWidgets('"Don\'t suggest this" drops a suggested song, and Undo brings it back', (t) async {
    final songs = library.recent;
    player.tracks.value = [songs[0]];
    player.index = 0;
    player.current.value = songs[0];
    player.appendSuggestions([songs[1], songs[2]]);
    List<String> queue() => [for (final q in player.tracks.value) q.id];
    await t.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: QueueList())),
      ),
    );
    await t.longPress(find.text(songs[1].title));
    await settle(t);
    await t.tap(find.text("Don't suggest this"));
    await settle(t);
    expect(t.takeException(), isNull);
    expect(library.isBlocked(songs[1]), isTrue);
    expect(queue(), [songs[0].id, songs[2].id]);

    await t.tap(find.text('Undo'));
    await settle(t);
    expect(library.isBlocked(songs[1]), isFalse);
    expect(queue(), [songs[0].id, songs[1].id, songs[2].id]);

    // A song swiped out of the queue is not suggested for it again.
    player.removeAt(1);
    player.appendSuggestions([songs[1], songs[3]]);
    expect(queue(), [songs[0].id, songs[2].id, songs[3].id]);

    // A song the listener queued stays, though it is not suggested any more.
    player.tracks.value = [...player.tracks.value, songs[4]];
    expect(player.dropSuggestion(songs[4]), isNull);

    // Settings lists the song and allows it again.
    library.block(songs[1]);
    await t.pumpWidget(const MaterialApp(home: RecommendationsPage()));
    await settle(t);
    final page = find.byType(Scrollable).first;
    await t.scrollUntilVisible(find.text('Allow'), 200, scrollable: page);
    await t.ensureVisible(find.text('Allow'));
    await settle(t);
    await t.tap(find.text('Allow'));
    await settle(t);
    expect(library.isBlocked(songs[1]), isFalse);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 7));
  });

  testWidgets('swiping a song in the queue removes it or adds it to a playlist', (t) async {
    final songs = library.recent;
    // The second song is queued twice.
    player.tracks.value = [songs[0], songs[1], songs[1], songs[2]];
    player.index = 0;
    player.current.value = songs[0];
    await t.pumpWidget(
      const MaterialApp(
        home: Material(child: SingleChildScrollView(child: QueueList())),
      ),
    );
    List<String> queue() => [for (final q in player.tracks.value) q.id];
    Future<void> swipe(Finder f, double dx) async {
      await t.drag(f, Offset(dx, 0));
      await settle(t);
    }

    await swipe(find.text(songs[1].title).first, -600);
    expect(queue(), [songs[0].id, songs[1].id, songs[2].id]);
    expect(t.takeException(), isNull);
    await swipe(find.text(songs[0].title), -600);
    expect(queue().first, songs[0].id, reason: 'the song playing stays');

    await swipe(find.text(songs[2].title), 600);
    expect(find.text('New playlist'), findsOneWidget);
    expect(find.text('Focus'), findsOneWidget);
    Navigator.of(t.element(find.text('Focus'))).pop();
    await settle(t);
    expect(queue(), [songs[0].id, songs[1].id, songs[2].id]);

    // In search, left means Play next.
    await t.pumpWidget(
      MaterialApp(
        home: Material(
          child: SwipeSong(
            songs[3],
            onLeft: () => player.addNext(songs[3]),
            child: SearchResult(songs[3], onPlay: () {}),
          ),
        ),
      ),
    );
    await swipe(find.text(songs[3].title), -600);
    expect(queue(), [songs[0].id, songs[3].id, songs[1].id, songs[2].id]);
    expect(find.text(songs[3].title), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  });
}
