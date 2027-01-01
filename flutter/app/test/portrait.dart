import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';

/// A drawn person, so that no real one is needed.
Future<Image> portrait(int who, [int width = 224, int height = 224]) async {
  final r = PictureRecorder();
  final c = Canvas(r);
  final (back, skin, hair, top) = const [
    (0xFFBFE3F2, 0xFFC98A5E, 0xFF2A1C16, 0xFFE2574C),
    (0xFFF6D9A8, 0xFF9A6240, 0xFF17110F, 0xFF2F7D6B),
    (0xFFD9CCF2, 0xFFE2AE86, 0xFF5B3320, 0xFF3A55A4),
    (0xFFC6E8C4, 0xFFB97A50, 0xFF3A2620, 0xFFF2B233),
  ][who % 4];
  Paint p(int color) => Paint()
    ..color = Color(color)
    ..isAntiAlias = true;
  c.drawRect(Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()), p(back));
  c.translate(width / 2, height / 2);
  c.scale(height / 224);
  final long = who.isEven;
  if (long) c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(-58, -72, 116, 150), const Radius.circular(56)), p(hair));
  c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(-84, 62, 168, 120), const Radius.circular(60)), p(top));
  c.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(-19, 30, 38, 50), const Radius.circular(18)), p(skin));
  c.drawOval(const Rect.fromLTWH(-45, -58, 90, 108), p(skin));
  c.drawArc(const Rect.fromLTWH(-51, -76, 102, 92), 3.14, 3.15, true, p(hair));
  for (final x in [-18.0, 18.0]) {
    c.drawCircle(Offset(x, -2), 4.5, p(0xFF1B1512));
  }
  c.drawArc(
    const Rect.fromLTWH(-17, 4, 34, 26),
    .5,
    2.15,
    false,
    p(0xFF1B1512)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round,
  );
  return r.endRecording().toImage(width, height);
}

/// Pictures are opened outside the test's own clock, so both need turns.
Future<void> settle(WidgetTester tester, [Future<void>? job]) async {
  for (var i = 0; i < 6; i++) {
    await tester.pumpAndSettle();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
  }
  await tester.pumpAndSettle();
  await job;
}
