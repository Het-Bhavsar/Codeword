// Other screen sizes, text sizes and an open keyboard, for the same walk
// through every screen: `FIT=320x568@1.6+260 flutter test test/shots.dart`.
// Lists what does not fit, and puts pictures into /tmp/fit.
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final fit = Platform.environment['FIT'];

class _ToFolder extends GoldenFileComparator {
  @override
  Future<bool> compare(Uint8List bytes, Uri golden) async {
    final f = File('/tmp/fit/$fit/${golden.pathSegments.last}')..createSync(recursive: true);
    f.writeAsBytesSync(bytes);
    return true;
  }

  @override
  Future<void> update(Uri golden, Uint8List bytes) => compare(bytes, golden);
}

/// Does nothing unless FIT is set.
void fitTo(WidgetTester tester) {
  if (fit == null) return;
  final m = RegExp(r'^(\d+)x(\d+)@([\d.]+)(?:\+(\d+))?$').firstMatch(fit!)!;
  final ratio = tester.view.devicePixelRatio;
  tester.view
    ..physicalSize = Size(double.parse(m[1]!), double.parse(m[2]!)) * ratio
    ..padding = FakeViewPadding(top: 24 * ratio, bottom: 20 * ratio);
  tester.platformDispatcher.textScaleFactorTestValue = double.parse(m[3]!);
  final keys = double.parse(m[4] ?? '0') * ratio;
  if (keys > 0) tester.view.viewInsets = FakeViewPadding(bottom: keys);
  goldenFileComparator = _ToFolder();
  WidgetController.hitTestWarningShouldBeFatal = false;
  final before = FlutterError.onError;
  final seen = <String>{};
  FlutterError.onError = (d) {
    final what = d.exceptionAsString().split('\n').first;
    if (!what.contains('overflowed')) return before?.call(d);
    final where = RegExp(r'lib/\w+\.dart:\d+').firstMatch(d.toString())?[0] ?? '?';
    // ignore: avoid_print
    if (seen.add('$where $what')) print('FIT $fit $where $what');
  };
  addTearDown(() => FlutterError.onError = before);
  addTearDown(tester.platformDispatcher.clearAllTestValues);
}

/// Scrolls to it first if the screen is too small to show it.
Future<void> _bring(WidgetTester tester, Finder f) async {
  if (fit == null) return;
  bool there() {
    try {
      return f.evaluate().isNotEmpty;
    } on StateError {
      return false;
    }
  }

  if (!there()) {
    for (final way in [-80.0, 80.0]) {
      for (var i = 0; i < 50 && !there(); i++) {
        final down = find.byType(Scrollable).evaluate().where((e) => (e.widget as Scrollable).axisDirection == AxisDirection.down);
        if (down.isEmpty) break;
        await tester.drag(find.byElementPredicate((e) => e == down.last), Offset(0, way), warnIfMissed: false);
        await tester.pumpAndSettle();
      }
    }
  }
  if (Scrollable.maybeOf(tester.element(f.first)) != null) await Scrollable.ensureVisible(tester.element(f.first), alignment: .4);
  await tester.pumpAndSettle();
}

Future<void> tapSeen(WidgetTester tester, Finder f) async {
  await _bring(tester, f);
  await tester.tap(f);
}

Future<void> typeSeen(WidgetTester tester, Finder f, String text) async {
  await _bring(tester, f);
  await tester.enterText(f, text);
}
