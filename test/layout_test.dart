import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/jam.dart';
import 'package:loop/core/library.dart';
import 'package:loop/core/models.dart';
import 'package:loop/core/player.dart';
import 'package:loop/core/plugins.dart';
import 'package:loop/main.dart';
import 'package:loop/ui/customize.dart';
import 'package:loop/ui/glass.dart';
import 'package:loop/ui/nav_bar.dart';
import 'package:loop/ui/now_playing.dart';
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
    library = Library()
      ..recent = [
        for (var i = 1; i < 8; i++)
          Track(id: 'p::$i', title: 'Song number $i', artist: 'Artist $i'),
      ];
    player = LoopPlayer(plugins, library);
    jam = Jam(player);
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
        Icons.extension_rounded,
      ].indexed) {
        final bar = find.byType(name == 'landscape' ? LoopNavRail : LoopNavBar);
        await t.tap(find.descendant(of: bar, matching: find.byIcon(icon)));
        await t.pump();
        await t.pump(const Duration(milliseconds: 600));
        await shot(t, '$name-$i');
      }
    }
    await t.tap(find.text('Customize').first, warnIfMissed: false);
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 600));
    if (find.byType(CustomizePage).evaluate().isNotEmpty) {
      await shot(t, 'customize-landscape');
      await size(t, portrait);
      expect(find.byType(CustomizePage), findsOneWidget, reason: 'rotation kept the page');
      await shot(t, 'customize-portrait');
    }
    openNowPlaying(t.element(find.byType(Shell)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 700));
    await size(t, portrait);
    await shot(t, 'player-portrait');
    await size(t, landscape);
    await shot(t, 'player-landscape');
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 50));
  });
}
