import 'package:flutter_test/flutter_test.dart';
import 'package:loop/ui/nav_bar.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('bar stays slim with a status bar inset and large text', (tester) async {
    var tapped = -1;
    await tester.pumpWidget(MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(
          padding: EdgeInsets.only(top: 48, bottom: 24),
          textScaler: TextScaler.linear(2),
        ),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            width: 340,
            child: LoopNavBar(index: 0, onTap: (i) => tapped = i),
          ),
        ),
      ),
    ));
    expect(tester.getSize(find.byType(LoopNavBar)).height, LoopNavBar.height);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byIcon(Icons.extension_rounded));
    expect(tapped, 3);
  });
}
