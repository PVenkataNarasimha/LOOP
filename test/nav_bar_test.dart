import 'package:flutter_test/flutter_test.dart';
import 'package:loop/ui/nav_bar.dart';
import 'package:material_ui/material_ui.dart';

Widget frame(Widget child, Size size, EdgeInsets padding) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(size: size, padding: padding),
    child: Align(
      child: SizedBox(width: size.width, child: child),
    ),
  ),
);

void main() {
  testWidgets('bottom bar keeps four labels and has no gap above the icons', (tester) async {
    var tapped = -1;
    await tester.pumpWidget(
      frame(
        LoopNavBar(index: 0, onTap: (i) => tapped = i),
        const Size(340, 700),
        const EdgeInsets.only(top: 48, bottom: 24),
      ),
    );
    expect(tester.getSize(find.byType(LoopNavBar)).height, 64);
    for (final t in ['Home', 'Search', 'Library', 'Settings']) {
      expect(find.text(t), findsOneWidget);
    }
    final gap =
        tester.getTopLeft(find.byIcon(Icons.home_rounded)).dy -
        tester.getTopLeft(find.byType(LoopNavBar)).dy;
    expect(gap, lessThan(20));
    await tester.tap(find.text('Settings'));
    expect(tapped, 3);
  });

  testWidgets('side bar fits a short landscape screen', (tester) async {
    var tapped = -1;
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          child: SizedBox(
            width: LoopNavRail.width,
            height: 300,
            child: LoopNavRail(index: 1, onTap: (i) => tapped = i),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byIcon(Icons.library_music_rounded));
    expect(tapped, 2);
  });
}
