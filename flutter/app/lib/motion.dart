import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// A closed curve around a centre: a circle, or one with [waves] petals.
class Petal {
  const Petal(this.waves, this.depth, [this.turn = 0]);

  final int waves;
  final double depth;
  final double turn;

  static const circle = Petal(0, 0);

  /// Distance from the centre at [a], where 1 is the outermost point.
  double radius(double a) => (1 + depth * math.cos(waves * (a - turn))) / (1 + depth);

  /// Any two shapes blend, because both are just a distance for each angle.
  static Path path(Rect box, Petal from, [Petal? to, double t = 1, double spin = 0]) {
    const points = 120;
    final c = box.center;
    final p = Path();
    for (var i = 0; i < points; i++) {
      final a = i / points * 2 * math.pi;
      final r = to == null ? from.radius(a) : from.radius(a) * (1 - t) + to.radius(a) * t;
      final x = c.dx + box.width / 2 * r * math.cos(a + spin), y = c.dy + box.height / 2 * r * math.sin(a + spin);
      i == 0 ? p.moveTo(x, y) : p.lineTo(x, y);
    }
    return p..close();
  }

  @override
  bool operator ==(Object other) => other is Petal && other.waves == waves && other.depth == depth && other.turn == turn;
  @override
  int get hashCode => Object.hash(waves, depth, turn);
}

/// Petals for people checked face to face. The count only sets them apart.
Petal checkedShape(int seed) => const [Petal(6, .1), Petal(5, .12), Petal(4, .14), Petal(7, .085)][seed % 4];
const unchecked = Petal.circle;
const groupShape = Petal(4, .06, math.pi / 4);

/// A spring that starts at 0, overshoots, and rests at 1.
class Spring extends Curve {
  const Spring([this.damping = .5, this.speed = 14]);

  /// Lower bounces more.
  final double damping, speed;

  @override
  double transformInternal(double t) {
    final w = speed * math.sqrt(1 - damping * damping);
    final v = math.exp(-damping * speed * t) * (math.cos(w * t) + damping * speed / w * math.sin(w * t));
    // Ends exactly at rest.
    return 1 - v * (1 - t * t * t * t);
  }
}

const bouncy = Spring(.42, 13);
const soft = Spring(.72, 11);

/// The phone's own setting for people whom motion makes ill.
bool isCalm(BuildContext c) => MediaQuery.disableAnimationsOf(c);
Duration ms(BuildContext c, int n) => Duration(milliseconds: isCalm(c) ? 0 : n);

class PetalPainter extends CustomPainter {
  PetalPainter(this.color, this.from, [this.to, this.t = 1, this.spin = 0, this.stroke = 0]);
  final Color color;
  final Petal from;
  final Petal? to;
  final double t, spin, stroke;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Petal.path((Offset.zero & size).deflate(stroke / 2), from, to, t, spin),
    Paint()
      ..color = color
      ..style = stroke > 0 ? PaintingStyle.stroke : PaintingStyle.fill
      ..strokeWidth = stroke,
  );

  @override
  bool shouldRepaint(PetalPainter o) =>
      o.color != color || o.from != from || o.to != to || o.t != t || o.spin != spin || o.stroke != stroke;
}

/// A coloured shape that springs into any new shape it is given.
class Morph extends StatefulWidget {
  const Morph(this.shape, {super.key, required this.color, this.size, this.child, this.stroke = 0, this.spins = .35});

  final Petal shape;
  final Color color;
  final double? size;
  final double stroke;

  /// How far it turns while changing, in whole turns.
  final double spins;
  final Widget? child;

  @override
  State<Morph> createState() => _MorphState();
}

class _MorphState extends State<Morph> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 750), value: 1);
  late Petal _from = widget.shape;
  late Color _was = widget.color;

  @override
  void didUpdateWidget(Morph old) {
    super.didUpdateWidget(old);
    if (old.shape == widget.shape && old.color == widget.color) return;
    _from = old.shape;
    _was = old.color;
    isCalm(context) ? _c.value = 1 : _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget w = AnimatedBuilder(
      animation: _c,
      builder: (_, child) {
        final t = _from == widget.shape ? 1.0 : bouncy.transform(_c.value);
        return CustomPaint(
          painter: PetalPainter(
            Color.lerp(_was, widget.color, Curves.easeOut.transform(_c.value))!,
            _from,
            widget.shape,
            t,
            (1 - t) * -2 * math.pi * widget.spins,
            widget.stroke,
          ),
          child: child,
        );
      },
      child: Center(child: widget.child),
    );
    return widget.size == null ? w : SizedBox.square(dimension: widget.size, child: w);
  }
}

/// Springs in when it first appears.
class PopIn extends StatefulWidget {
  const PopIn({
    super.key,
    required this.child,
    this.delay = 0,
    this.from = const Offset(0, 24),
    this.scale = .5,
    this.turn = 0,
    this.align = Alignment.center,
    this.isOn = true,
    this.curve = soft,
  });

  final Widget child;
  final int delay;
  final Offset from;
  final double scale, turn;
  final Alignment align;

  /// Off shows the child at once.
  final bool isOn;
  final Curve curve;

  @override
  State<PopIn> createState() => _PopInState();
}

class _PopInState extends State<PopIn> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: 650 + widget.delay),
    value: widget.isOn ? 0 : 1,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started || !widget.isOn) return;
    _started = true;
    isCalm(context) ? _c.value = 1 : _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    child: widget.child,
    builder: (_, child) {
      final x = Interval(widget.delay / (650 + widget.delay), 1).transform(_c.value);
      final t = widget.curve.transform(x), s = widget.scale + (1 - widget.scale) * t;
      // The same tree before and after, so that the child keeps its state.
      return Opacity(
        opacity: (x * 4).clamp(0, 1),
        child: Transform(
          alignment: widget.align,
          transform: Matrix4.translationValues(widget.from.dx * (1 - t), widget.from.dy * (1 - t), 0)
            ..rotateZ(widget.turn * (1 - t))
            ..scaleByDouble(s, s, 1, 1),
          child: child,
        ),
      );
    },
  );
}

/// Shrinks a little under the finger and springs back.
class Press extends StatefulWidget {
  const Press({super.key, required this.onTap, required this.child, this.tooltip, this.label, this.onLongPress});

  final VoidCallback? onTap, onLongPress;
  final Widget child;
  final String? tooltip, label;

  @override
  State<Press> createState() => _PressState();
}

class _PressState extends State<Press> with SingleTickerProviderStateMixin {
  late final _c = AnimationController.unbounded(vsync: this, value: 1);
  bool _focused = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _down() => isCalm(context) ? null : _c.animateTo(.92, duration: const Duration(milliseconds: 90), curve: Curves.easeOut);
  void _up() {
    if (isCalm(context)) return;
    _c.animateWith(
      SpringSimulation(const SpringDescription(mass: 1, stiffness: 420, damping: 15), _c.value, 1, _c.velocity, snapToEnd: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    final on = widget.onTap != null;
    Widget w = Semantics(
      button: true,
      enabled: on,
      label: widget.label,
      child: FocusableActionDetector(
        enabled: on,
        mouseCursor: on ? SystemMouseCursors.click : MouseCursor.defer,
        onShowFocusHighlight: (f) => setState(() => _focused = f),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap?.call();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onLongPress: widget.onLongPress,
          onTapDown: on ? (_) => _down() : null,
          onTapUp: on ? (_) => _up() : null,
          onTapCancel: on ? _up : null,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: _focused
                ? BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: Theme.of(context).colorScheme.onSurface, width: 3),
                  )
                : const BoxDecoration(),
            child: AnimatedBuilder(
              animation: _c,
              child: widget.child,
              builder: (_, child) => Transform.scale(scale: _c.value, child: child),
            ),
          ),
        ),
      ),
    );
    if (widget.tooltip != null) w = Tooltip(message: widget.tooltip, child: w);
    return w;
  }
}

/// A wiggle for "no".
class Shake extends StatefulWidget {
  const Shake({super.key, required this.count, required this.child});

  /// Shakes each time this goes up.
  final int count;
  final Widget child;

  @override
  State<Shake> createState() => _ShakeState();
}

class _ShakeState extends State<Shake> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 420), value: 1);

  @override
  void didUpdateWidget(Shake old) {
    super.didUpdateWidget(old);
    if (widget.count <= old.count) return;
    HapticFeedback.heavyImpact();
    if (!isCalm(context)) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    child: widget.child,
    builder: (_, child) => Transform.translate(offset: Offset(math.sin(_c.value * math.pi * 5) * 14 * (1 - _c.value), 0), child: child),
  );
}

/// Opens a page out of the shape that was touched, and back into it.
/// Dragging from the left edge closes it under the finger.
class GrowRoute<T> extends PageRoute<T> {
  GrowRoute({required this.builder, this.from, this.shape = Petal.circle, this.color});

  final WidgetBuilder builder;

  /// Where the touched thing is on the screen now, or null if it has gone.
  final Rect? Function()? from;
  final Petal shape;
  final Color? color;

  @override
  Color? get barrierColor => null;
  @override
  String? get barrierLabel => null;
  @override
  bool get maintainState => true;
  @override
  Duration get transitionDuration => const Duration(milliseconds: 520);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 340);

  @override
  Widget buildPage(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation) =>
      Semantics(scopesRoute: true, explicitChildNodes: true, child: builder(context));

  void _dragStart() => navigator!.didStartUserGesture();
  void _drag(double part) => controller!.value -= part;
  void _dragEnd(double speed) {
    final nav = navigator!;
    final c = controller!;
    if (isCurrent && (speed > 1 || (speed > -1 && c.value < .6))) {
      nav.pop();
    } else {
      c.animateTo(1, duration: const Duration(milliseconds: 260), curve: Curves.easeOut);
    }
    // Other routes ignore touches until the move has finished.
    if (!c.isAnimating) return nav.didStopUserGesture();
    void done(AnimationStatus s) {
      if (s.isAnimating) return;
      c.removeStatusListener(done);
      nav.didStopUserGesture();
    }

    c.addStatusListener(done);
  }

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    final a = animation;
    final w = MediaQuery.sizeOf(context).width;
    final body = Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (!isFirst)
          PositionedDirectional(
            start: 0,
            top: 0,
            bottom: 0,
            width: math.max(20, MediaQuery.paddingOf(context).left + 20),
            child: ExcludeSemantics(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragStart: (_) => _dragStart(),
                onHorizontalDragUpdate: (d) => _drag(d.primaryDelta! / w),
                onHorizontalDragEnd: (d) => _dragEnd(d.velocity.pixelsPerSecond.dx / w),
                onHorizontalDragCancel: () {
                  if (navigator?.userGestureInProgress ?? false) _dragEnd(0);
                },
              ),
            ),
          ),
      ],
    );
    if (isCalm(context)) return FadeTransition(opacity: a, child: body);
    return AnimatedBuilder(
      animation: a,
      child: body,
      builder: (context, child) {
        final v = a.value;
        final dragging = navigator?.userGestureInProgress ?? false;
        final t = dragging
            ? v
            : a.status == AnimationStatus.reverse
            ? Curves.easeInOutCubic.transform(v)
            : Curves.easeInOutQuad.transform(v);
        // Full colour at first, gone once the page is large.
        final tint = color == null ? 0.0 : (1 - (t - .25) / .5).clamp(0.0, 1.0);
        return ClipPath(
          clipper: _Grow(from?.call(), shape, t),
          child: Stack(
            fit: StackFit.expand,
            children: [
              child!,
              if (tint > 0)
                IgnorePointer(
                  child: ColoredBox(color: color!.withValues(alpha: tint)),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _Grow extends CustomClipper<Path> {
  _Grow(this.from, this.shape, this.t);
  final Rect? from;
  final Petal shape;
  final double t;

  @override
  Path getClip(Size size) {
    if (t >= 1) return Path()..addRect(Offset.zero & size);
    final a = from ?? Rect.fromCircle(center: Offset(size.width / 2, size.height), radius: 1);
    final c = a.center;
    final far = [
      Offset.zero,
      Offset(size.width, 0),
      Offset(0, size.height),
      Offset(size.width, size.height),
    ].map((p) => (p - c).distance).reduce(math.max);
    final start = a.shortestSide / 2;
    // The dips of the petals have to clear the corners too.
    final r = start + (far / (1 - shape.depth) * (1 + shape.depth) * 1.02 - start) * t;
    return Petal.path(Rect.fromCircle(center: c, radius: r), shape, null, 1, t * .9);
  }

  @override
  bool shouldReclip(_Grow o) => o.t != t || o.from != from;
}

/// Where a widget is on the screen, for as long as it is there.
Rect? Function() placeOf(BuildContext context) {
  final box = context.findRenderObject();
  return () => box is RenderBox && box.attached && box.hasSize ? box.localToGlobal(Offset.zero) & box.size : null;
}
