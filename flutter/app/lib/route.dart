import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'look.dart';
import 'motion.dart';

/// The first screen's picture: how a message gets to a friend in most chat
/// apps, and then in this one. Plays once, and again when touched.
///
/// It has to stay true. Other apps' servers mostly cannot read messages
/// either, so what the picture shows is what they can see: who and when.
class RouteStory extends StatefulWidget {
  const RouteStory({super.key});

  @override
  State<RouteStory> createState() => _RouteStoryState();
}

const _length = 11.0, _turn = 5.5;

class _RouteStoryState extends State<RouteStory> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: (_length * 1000).round()),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    isCalm(context) ? _c.value = 1 : _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  /// Without motion, a touch swaps between the two halves.
  void _again() => isCalm(context) ? _c.value = _c.value < 1 ? 1 : 3.2 / _length : _c.forward(from: 0);

  static const _theirs = (
    'Most chat apps',
    'Your message goes through their server. Even when it can’t read it, it can see who you write to, and when.',
  );
  static const _ours = (
    'This app',
    'Near each other, it goes straight from your phone to your friend’s. Farther away, a relay passes it on and can’t read it.',
  );

  @override
  Widget build(BuildContext context) {
    final look = Look.of(context);
    final style = DefaultTextStyle.of(context).style.copyWith(color: look.text, fontWeight: FontWeight.w700, fontSize: 13.5);
    Widget words((String, String) w) => Column(
      key: ValueKey(w.$1),
      children: [
        Text(
          w.$1,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 4),
        Text(
          w.$2,
          textAlign: TextAlign.center,
          style: TextStyle(color: look.faint, fontSize: 16, height: 1.35),
        ),
      ],
    );
    return Semantics(
      container: true,
      label: '${_theirs.$1}: ${_theirs.$2} ${_ours.$1}: ${_ours.$2}',
      hint: 'Plays again',
      onTap: _again,
      child: ExcludeSemantics(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _again,
          child: Column(
            children: [
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 400),
                  child: AspectRatio(
                    aspectRatio: 340 / 226,
                    child: RepaintBoundary(child: CustomPaint(painter: _Story(_c, look, style))),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              AnimatedBuilder(
                animation: _c,
                builder: (context, _) {
                  final ours = _c.value * _length >= _turn;
                  // Both take up their room, so that nothing below moves.
                  return Stack(
                    alignment: Alignment.topCenter,
                    children: [
                      for (final (w, on) in [(_theirs, !ours), (_ours, ours)])
                        AnimatedSlide(
                          offset: Offset(0, on ? 0 : .12),
                          duration: ms(context, 420),
                          curve: soft,
                          child: AnimatedOpacity(opacity: on ? 1 : 0, duration: ms(context, 220), child: words(w)),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Story extends CustomPainter {
  _Story(this.time, this.look, this.style) : super(repaint: time);
  final Animation<double> time;
  final Look look;
  final TextStyle style;

  static const _server = Offset(170, 48);

  @override
  bool shouldRepaint(_Story o) => o.look != look || o.style != style;

  @override
  void paint(Canvas canvas, Size size) {
    final t = time.value * _length;
    double part(double from, double to) => ((t - from) / (to - from)).clamp(0.0, 1.0);
    double spring(double from, [Curve c = bouncy]) => c.transform(part(from, from + .75));
    double ease(double from, double to) => Curves.easeInOut.transform(part(from, to));
    double bump(double at) => math.sin(part(at, at + .5) * math.pi * 3) * (1 - part(at, at + .5));

    canvas.scale(size.width / 340);

    // They come closer once the server has gone.
    final near = spring(_turn + .25, soft) * 34;
    final you = Offset(48 + near, 148), friend = Offset(292 - near, 148);
    final gone = Curves.easeInBack.transform(part(_turn - .35, _turn + .15));
    final server = spring(.55) * (1 - gone);

    // The long way, in two halves.
    final up = Path()
      ..moveTo(you.dx, you.dy - 50)
      ..quadraticBezierTo(50, 46, _server.dx - 44, _server.dy);
    final down = Path()
      ..moveTo(_server.dx + 44, _server.dy)
      ..quadraticBezierTo(290, 46, friend.dx, friend.dy - 50);
    final wire = Paint()
      ..color = look.faint.withValues(alpha: .6 * (1 - part(_turn - .35, _turn)))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    for (final (path, from) in [(up, .7), (down, .9)]) {
      final m = path.computeMetrics().first;
      for (var d = 0.0; d < m.length * ease(from, from + .5); d += 9) {
        canvas.drawPath(m.extractPath(d, d + 3), wire);
      }
    }

    // The short way.
    final straight = ease(_turn + .5, _turn + .9);
    final a = you + const Offset(32, 0), b = friend - const Offset(32, 0);
    if (straight > 0) {
      canvas.drawLine(
        a,
        Offset.lerp(a, b, straight)!,
        Paint()
          ..color = hues[2]
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round,
      );
    }

    // Where the message is now.
    Offset along(Path p, double x) {
      final m = p.computeMetrics().first;
      return m.getTangentForOffset(m.length * x)!.position;
    }

    Offset hop(Offset from, Offset to, double x) => Offset.lerp(from, to, x)! - Offset(0, math.sin(x * math.pi) * 62);
    Offset? at;
    var mine = true;
    var grow = 1.0;
    if (t >= 1.1 && t < 4.3) {
      at = t < 2.9 ? along(up, ease(1.1, 2)) : along(down, ease(2.9, 3.8));
      if (t >= 2 && t < 2.9) at = Offset.lerp(at, _server + const Offset(44, 0), ease(2, 2.9));
      grow = spring(1.1) * (1 - part(3.85, 4.1));
    } else if (t >= _turn + 1 && t < _turn + 2.1) {
      at = hop(a, b, ease(_turn + 1, _turn + 1.8));
      grow = spring(_turn + 1) * (1 - part(_turn + 1.85, _turn + 2.05));
    } else if (t >= _turn + 2.3) {
      // The answer stays above the line at the end, as the last thing seen.
      mine = false;
      at = hop(b, a, ease(_turn + 2.3, _turn + 3.3) * .5);
      grow = spring(_turn + 2.3);
    }

    _phone(canvas, you, 'You', hues[0], const Petal(6, .1, .2), spring(0), bump(_turn + 3.3) * .6, t);
    _phone(canvas, friend, 'Your friend', hues[1], const Petal(5, .12), spring(.15), bump(3.85) + bump(_turn + 1.85), t);

    if (server > 0.01) {
      canvas
        ..save()
        ..translate(_server.dx, _server.dy + gone * 50)
        ..rotate(gone * .5)
        ..scale(server * (1 + .06 * bump(2)), server * (1 - .1 * bump(2)));
      for (var i = 0; i < 3; i++) {
        final r = RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(0, (i - 1) * 21), width: 86, height: 18),
          const Radius.circular(7),
        );
        canvas.drawRRect(r, Paint()..color = look.text);
        final busy = t > 2 && t < 2.9 && (t * 9).floor() % 3 == i;
        canvas.drawCircle(Offset(-32, (i - 1) * 21), 3.2, Paint()..color = busy ? sun : look.page.withValues(alpha: .55));
      }
      canvas.restore();
      _text(canvas, 'Their server', _server + const Offset(0, 44), look.faint, server.clamp(0, 1));
      // What it notes down.
      final note = spring(2.15) * (1 - gone);
      if (note > .01) {
        canvas
          ..save()
          ..translate(_server.dx, 117)
          ..scale(note);
        canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: 154, height: 29), const Radius.circular(15)),
          Paint()..color = sun,
        );
        _text(canvas, 'You to friend, 9:41', Offset.zero, ink);
        canvas.restore();
      }
    }

    // The ones who look on.
    final target = at ?? friend;
    for (final (i, p) in const [Offset(50, 30), Offset(290, 30), Offset(170, 180)].indexed) {
      final open = spring(1.2 + i * .22) * (1 - part(_turn - .4 + i * .06, _turn - .15 + i * .06));
      if (open <= .01) continue;
      // One blink each.
      final blink = 1 - math.sin(part(3.2 + i * .4, 3.4 + i * .4) * math.pi);
      for (final side in const [-1, 1]) {
        final c = p + Offset(side * 12.5, 0);
        final box = Rect.fromCenter(center: c, width: 23 * open.clamp(0, 1.15), height: math.max(2, 27 * open * blink));
        canvas.drawOval(box, Paint()..color = Colors.white);
        canvas.drawOval(
          box,
          Paint()
            ..color = ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5,
        );
        if (blink > .5 && open > .5) {
          final d = target - c;
          canvas.drawCircle(c + d / math.max(1, d.distance) * 5, 5, Paint()..color = ink);
        }
      }
    }

    if (at != null && grow > .01) _bubble(canvas, at, mine ? hues[0] : hues[1], grow);
  }

  void _phone(Canvas canvas, Offset c, String name, Color hue, Petal shape, double scale, double bump, double t) {
    canvas
      ..save()
      ..translate(c.dx, c.dy)
      ..scale(scale * (1 + bump * .1), scale * (1 - bump * .07));
    final body = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: 58, height: 96), const Radius.circular(15));
    canvas
      ..drawRRect(body, Paint()..color = look.raised)
      ..drawRRect(
        body.deflate(1.75),
        Paint()
          ..color = look.text
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.5,
      )
      ..drawPath(Petal.path(Rect.fromCircle(center: const Offset(0, -4), radius: 19), shape, null, 1, t * .35), Paint()..color = hue)
      ..drawLine(
        const Offset(-8, 36),
        const Offset(8, 36),
        Paint()
          ..color = look.text
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
    canvas.restore();
    _text(canvas, name, c + const Offset(0, 64), look.text, scale.clamp(0, 1));
  }

  /// Locked in both halves, because it is in most other apps too.
  void _bubble(Canvas canvas, Offset at, Color hue, double scale) {
    canvas
      ..save()
      ..translate(at.dx, at.dy)
      ..scale(scale);
    final box = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset.zero, width: 46, height: 33), const Radius.circular(14));
    canvas
      ..drawRRect(box.inflate(2.5), Paint()..color = look.page)
      ..drawRRect(box, Paint()..color = hue)
      ..drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(-7, -2.5, 14, 11), const Radius.circular(3)), Paint()..color = ink)
      ..drawArc(
        const Rect.fromLTWH(-4.5, -8, 9, 11),
        math.pi,
        math.pi,
        false,
        Paint()
          ..color = ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5,
      );
    canvas.restore();
  }

  void _text(Canvas canvas, String s, Offset c, Color color, [double alpha = 1]) {
    final p = TextPainter(
      text: TextSpan(
        text: s,
        style: style.copyWith(color: color.withValues(alpha: alpha)),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    p.paint(canvas, c - Offset(p.width / 2, p.height / 2));
    p.dispose();
  }
}
