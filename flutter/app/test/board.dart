// Draws the screens that are only designed: `flutter test test/board.dart --update-goldens`
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/look.dart';

import '../design/screens.dart';
import 'shots.dart' show fonts;

void main() {
  for (final b in Brightness.values) {
    testWidgets('designed, ${b.name}', (tester) async {
      debugDisableShadows = false;
      await tester.runAsync(fonts);
      tester.view
        ..physicalSize = const Size(1170, 2532)
        ..devicePixelRatio = 3
        ..padding = const FakeViewPadding(top: 141, bottom: 102);
      for (final (file, _, _, build) in designed) {
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey(file),
            debugShowCheckedModeBanner: false,
            theme: themeFor(b),
            home: Builder(builder: build),
          ),
        );
        await tester.pumpAndSettle();
        await expectLater(find.byType(MaterialApp), matchesGoldenFile('shots/${b.name}-design-$file.png'));
      }
      tester.view.reset();
      debugDisableShadows = true;
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
  }
}
