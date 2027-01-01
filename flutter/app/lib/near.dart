import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'look.dart';
import 'motion.dart';

/// Someone in Bluetooth range.
class Someone {
  const Someone(this.id, this.name, {required this.isChecked, required this.unread, this.picture});
  final ui.Image? picture;
  final int id;
  final String name;
  final bool isChecked;
  final int unread;
}

/// The most that fit. Anyone further stays in the list.
const mostNear = 6;

/// Places (as parts of the field) and sizes for one to six people.
const _spots = <List<(double, double, double)>>[
  [(.5, .5, 172)],
  [(.29, .44, 164), (.74, .56, 142)],
  [(.26, .40, 170), (.76, .25, 138), (.67, .76, 128)],
  [(.24, .28, 142), (.70, .22, 130), (.34, .78, 124), (.78, .72, 120)],
  [(.20, .25, 122), (.55, .20, 112), (.84, .44, 108), (.60, .78, 112), (.22, .76, 108)],
  [(.18, .24, 112), (.51, .20, 108), (.83, .28, 106), (.20, .76, 106), (.52, .74, 110), (.83, .78, 104)],
];

double nearHeight(int people) => switch (people) {
  0 => 0,
  1 => 196,
  2 => 220,
  3 => 300,
  _ => 290,
};

class _Ball {
  _Ball(this.who);
  Someone who;
  Offset at = Offset.zero, speed = Offset.zero, home = Offset.zero;
  double size = 100;
  bool isHeld = false, isPlaced = false;
}

/// People in range, floating. They can be grabbed and thrown, and drift back.
/// The drift ends by itself after a while, so an idle screen costs no battery.
class NearField extends StatefulWidget {
  const NearField({super.key, required this.people, required this.onOpen});
  final List<Someone> people;
  final void Function(Someone who, Rect? Function() from) onOpen;

  @override
  State<NearField> createState() => _NearFieldState();
}

class _NearFieldState extends State<NearField> with SingleTickerProviderStateMixin {
  static const _driftSecs = 12.0;

  final _balls = <int, _Ball>{};
  late final Ticker _ticker = createTicker(_step);
  final _frame = ValueNotifier(0);
  Size _size = Size.zero;
  Duration _last = Duration.zero;
  double _left = _driftSecs, _clock = 0;

  List<_Ball> get _now => [for (final p in widget.people) ?_balls[p.id]];

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(NearField old) {
    super.didUpdateWidget(old);
    final news = widget.people.length != old.people.length || widget.people.any((p) => p.unread > (_balls[p.id]?.who.unread ?? 0));
    _sync();
    if (news) _wake();
  }

  void _sync() {
    _balls.removeWhere((id, _) => !widget.people.any((p) => p.id == id));
    for (final p in widget.people) {
      (_balls[p.id] ??= _Ball(p)).who = p;
    }
  }

  void _layout(Size size) {
    final spots = _spots[widget.people.length.clamp(1, mostNear) - 1];
    final scale = (size.width / 390).clamp(.82, 1.25);
    for (final (i, b) in _now.indexed) {
      final (x, y, d) = spots[i];
      b
        ..size = d * math.min(scale, size.height / nearHeight(widget.people.length))
        ..home = Offset(x * size.width, y * size.height);
      if (!b.isPlaced || isCalm(context)) {
        b
          ..at = b.home
          ..isPlaced = true;
      }
    }
    if (size != _size) {
      _size = size;
      WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _wake() : null);
    }
  }

  void _wake() {
    _left = _driftSecs;
    if (!_ticker.isActive && !isCalm(context)) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _step(Duration t) {
    final dt = math.min(.032, (t - _last).inMicroseconds / 1e6);
    _last = t;
    _clock += dt;
    _left -= dt;
    final drift = (_left / 3).clamp(0.0, 1.0);
    final balls = _now;
    var moving = false;
    for (final (i, b) in balls.indexed) {
      if (b.isHeld) {
        moving = true;
        continue;
      }
      final goal = b.home + Offset(math.sin(_clock * .6 + i * 2) * 6, math.cos(_clock * .5 + i * 1.4) * 7) * drift;
      b.speed += ((goal - b.at) * 60 - b.speed * 6) * dt;
      b.at += b.speed * dt;
      moving |= b.speed.distance > .6 || (goal - b.at).distance > .4;
    }
    for (var i = 0; i < balls.length; i++) {
      for (var j = i + 1; j < balls.length; j++) {
        final a = balls[i], b = balls[j];
        final gap = b.at - a.at, d = math.max(gap.distance, 1.0), over = (a.size + b.size) / 2 - 6 - d;
        if (over <= 0) continue;
        final push = gap / d * over * 480 * dt;
        if (!a.isHeld) a.speed -= push;
        if (!b.isHeld) b.speed += push;
      }
    }
    _frame.value++;
    if (_left <= 0 && !moving) _ticker.stop();
    // Neighbours that lean on each other must not keep it running.
    if (_left < -4 && !balls.any((b) => b.isHeld)) _ticker.stop();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      _layout(box.biggest);
      return Stack(
        clipBehavior: Clip.none,
        children: [
          for (final b in _now)
            AnimatedBuilder(
              key: ValueKey(b.who.id),
              animation: _frame,
              child: PopIn(
                from: const Offset(0, 50),
                scale: .1,
                curve: bouncy,
                child: _Blob(b, onOpen: widget.onOpen, field: this),
              ),
              builder: (_, child) =>
                  Positioned(left: b.at.dx - b.size / 2, top: b.at.dy - b.size / 2, width: b.size, height: b.size, child: child!),
            ),
        ],
      );
    },
  );
}

class _Blob extends StatelessWidget {
  const _Blob(this.b, {required this.onOpen, required this.field});
  final _Ball b;
  final void Function(Someone, Rect? Function()) onOpen;
  final _NearFieldState field;

  @override
  Widget build(BuildContext context) {
    final p = b.who;
    return GestureDetector(
      onPanStart: (_) {
        HapticFeedback.selectionClick();
        b.isHeld = true;
        field._wake();
      },
      onPanUpdate: (d) {
        b.at += d.delta;
        if (isCalm(context)) field._frame.value++;
      },
      onPanEnd: (d) {
        b
          ..isHeld = false
          ..speed = d.velocity.pixelsPerSecond * .8;
        if (isCalm(context)) {
          b.at = b.home;
          field._frame.value++;
        }
        field._wake();
      },
      onPanCancel: () => b.isHeld = false,
      child: Press(
        label: '${p.name}, in range${p.isChecked ? ', checked' : ', not checked yet'}${p.unread > 0 ? ', ${p.unread} new' : ''}',
        onTap: () => onOpen(p, placeOf(context)),
        child: AnimatedBuilder(
          animation: field._frame,
          // Petals turn slowly while it drifts, and faster when thrown.
          builder: (_, child) => Stack(
            fit: StackFit.expand,
            children: [
              Transform.rotate(
                angle: p.isChecked ? field._clock * .16 + b.at.dx * .006 : 0,
                child: Morph(p.isChecked ? checkedShape(p.id) : unchecked, color: hueFor(p.id)),
              ),
              if (p.picture != null)
                Padding(
                  padding: EdgeInsets.all(b.size * .035),
                  child: InShape(
                    p.isChecked ? checkedShape(p.id) : unchecked,
                    spin: p.isChecked ? field._clock * .16 + b.at.dx * .006 : 0,
                    child: RawImage(image: p.picture, fit: BoxFit.cover, filterQuality: FilterQuality.medium),
                  ),
                ),
              child!,
            ],
          ),
          child: p.picture != null
              ? _Tag(p)
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: ExcludeSemantics(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        FittedBox(
                          child: Text(
                            p.name,
                            textScaler: TextScaler.noScaling,
                            style: const TextStyle(color: ink, fontSize: 22, height: 1.1, fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(height: 3),
                        PopIn(
                          key: ValueKey(p.unread),
                          isOn: p.unread > 0,
                          from: Offset.zero,
                          curve: bouncy,
                          child: p.unread > 0
                              ? Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                                  decoration: BoxDecoration(color: ink, borderRadius: BorderRadius.circular(12)),
                                  child: Text(
                                    '${p.unread} new',
                                    textScaler: TextScaler.noScaling,
                                    style: TextStyle(color: hueFor(p.id), fontSize: 14, fontWeight: FontWeight.w600),
                                  ),
                                )
                              : const Text(
                                  'In range',
                                  textScaler: TextScaler.noScaling,
                                  style: TextStyle(color: ink, fontSize: 14, fontWeight: FontWeight.w500),
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }
}

/// The name over someone's picture.
class _Tag extends StatelessWidget {
  const _Tag(this.p);
  final Someone p;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Align(
      alignment: const Alignment(0, .96),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 5),
          decoration: BoxDecoration(color: hueFor(p.id), borderRadius: BorderRadius.circular(18)),
          child: Text(
            p.unread > 0 ? '${p.name}, ${p.unread} new' : p.name,
            textScaler: TextScaler.noScaling,
            style: const TextStyle(color: ink, fontSize: 17, height: 1.15, fontWeight: FontWeight.w700),
          ),
        ),
      ),
    ),
  );
}
