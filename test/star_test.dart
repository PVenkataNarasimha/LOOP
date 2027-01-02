import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loop/core/library.dart';
import 'package:loop/core/models.dart';
import 'package:loop/ui/glass.dart';
import 'package:loop/ui/star.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const song = Track(id: 'src::1', title: 'One', artist: 'X');
  final opened = <Object?>[];
  var browser = true;
  String? copied;

  void play(int times) {
    for (var i = 0; i < times; i++) {
      library.addPlay(song, DateTime(2027));
    }
  }

  setUpAll(() => library = Library());

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    library.plays.clear();
    opened.clear();
    browser = true;
    copied = null;
  });

  Future<BuildContext> start(WidgetTester t) async {
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('loop/power'), (c) async {
      if (c.method == 'openUrl') opened.add(c.arguments);
      return browser;
    });
    m.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') copied = (c.arguments as Map)['text'] as String;
      return null;
    });
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: Text('home'))));
    return t.element(find.text('home'));
  }

  Future<void> ask(WidgetTester t, BuildContext c, String answer) async {
    askForStar(c);
    await t.pumpAndSettle();
    expect(find.byType(StarSheet), findsOneWidget);
    await t.tap(find.text(answer));
    await t.pumpAndSettle();
    expect(find.byType(StarSheet), findsNothing);
  }

  testWidgets('asks after 30 songs, once more after 100 others, then never', (t) async {
    final c = await start(t);
    play(starAfter - 1);
    expect(await starDue(), isFalse);
    play(1);
    expect(await starDue(), isTrue);
    await ask(t, c, 'Maybe later');
    expect(opened, isEmpty);
    expect(await starDue(), isFalse);
    play(starAgainAfter);
    expect(await starDue(), isTrue);
    await ask(t, c, 'Maybe later');
    play(1000);
    expect(await starDue(), isFalse);
    await t.pump(const Duration(seconds: 5)); // The library's save timer.
  });

  testWidgets('a yes opens GitHub and ends the asking', (t) async {
    final c = await start(t);
    play(starAfter);
    await ask(t, c, 'Star on GitHub');
    expect(opened, [repoUrl]);
    play(1000);
    expect(await starDue(), isFalse);
    await t.pump(const Duration(seconds: 5)); // The library's save timer.
  });

  testWidgets('without a browser the link is copied', (t) async {
    browser = false;
    final c = await start(t);
    await openRepo(c);
    await t.pumpAndSettle();
    expect(copied, repoUrl);
    expect(find.textContaining('copied'), findsOneWidget);
  });
}
