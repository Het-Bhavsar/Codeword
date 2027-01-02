import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'look.dart';
import 'motion.dart';

class MenuItem {
  const MenuItem(this.icon, this.text, this.job, {this.isRed = false});
  final IconData icon;
  final String text;
  final VoidCallback job;
  final bool isRed;
}

const _few = ['👍', '❤️', '😂', '😮', '😢', '🙏'];
const _many = [
  '🔥', '🎉', '👏', '💯', '😍', '🥳', '😅', '🤣', //
  '😊', '😎', '🤔', '🙄', '😴', '😡', '🤯', '😭',
  '🥺', '😱', '🤗', '🤝', '💪', '👀', '✅', '❌',
  '💔', '💚', '✨', '🌸', '☕', '🍕', '🎂', '🚀', '🌙', '🙌',
];

/// A message lifted out of the chat, with reactions above it and the rest
/// below. Gives back what to do once it has closed.
class MessageMenu extends PopupRoute<VoidCallback> {
  MessageMenu({
    required this.place,
    required this.bubble,
    required this.theme,
    required this.isMine,
    required this.hue,
    required this.mine,
    required this.onReact,
    required this.items,
  });

  /// Where the message is now.
  final Rect place;
  final Widget bubble;
  final ThemeData theme;
  final bool isMine;
  final Color hue;

  /// The reaction given before.
  final String? mine;
  final void Function(String emoji) onReact;
  final List<MenuItem> items;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => true;
  @override
  String get barrierLabel => 'Close';
  @override
  Duration get transitionDuration => const Duration(milliseconds: 420);
  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 190);

  @override
  Widget buildPage(BuildContext context, Animation<double> a, Animation<double> b) => Theme(data: theme, child: _Menu(this, a));
}

class _Menu extends StatefulWidget {
  const _Menu(this.r, this.a);
  final MessageMenu r;
  final Animation<double> a;

  @override
  State<_Menu> createState() => _MenuState();
}

class _MenuState extends State<_Menu> {
  bool _all = false;

  MessageMenu get r => widget.r;

  void _close(VoidCallback job) => Navigator.pop(context, job);

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final page = MediaQuery.sizeOf(context), safe = MediaQuery.paddingOf(context);
    final line = math.max(52.0, MediaQuery.textScalerOf(context).scale(17) * 1.3 + 26);
    const gap = 10.0;
    final top = safe.top + 8, bottom = page.height - safe.bottom - 12;
    final reactions = _all ? math.min(228.0, math.max(120.0, bottom - top - 2 * gap - 60 - 2 * line)) : 64.0;
    // The message gives way first, then the list scrolls.
    final room = bottom - top - reactions - 2 * gap;
    final list = math.min(r.items.length * line, room - 60);
    final message = math.min(r.place.height, room - list);
    // The two limits can be equal but for rounding.
    final highest = top + reactions + gap;
    final y = r.place.top.clamp(highest, math.max(highest, bottom - list - gap - message));
    final side = r.isMine ? Alignment.centerRight : Alignment.centerLeft;
    final calm = isCalm(context);

    return AnimatedBuilder(
      animation: widget.a,
      builder: (context, _) {
        final leaving = widget.a.status == AnimationStatus.reverse;
        final t = calm || leaving ? 1.0 : soft.transform(widget.a.value);
        final fade = leaving ? widget.a.value : Curves.easeOut.transform((widget.a.value * 2.4).clamp(0, 1));
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                onTap: () => Navigator.pop(context),
                child: ColoredBox(color: l.page.withValues(alpha: .88 * fade)),
              ),
            ),
            AnimatedPositioned(
              duration: ms(context, 260),
              curve: Curves.easeOutCubic,
              left: r.place.left,
              width: r.place.width,
              top: leaving ? r.place.top + (y - r.place.top) * widget.a.value : r.place.top + (y - r.place.top) * t,
              height: message,
              child: IgnorePointer(
                child: Transform.scale(
                  scale: 1 + .035 * (leaving ? widget.a.value : t),
                  alignment: side,
                  child: ClipRect(
                    clipBehavior: message < r.place.height ? Clip.hardEdge : Clip.none,
                    child: OverflowBox(alignment: Alignment.topCenter, minHeight: 0, maxHeight: double.infinity, child: r.bubble),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 12 + safe.left,
              right: 12 + safe.right,
              top: y - gap - reactions,
              height: reactions,
              child: Opacity(
                opacity: fade,
                child: Align(alignment: side, child: _reactions(l, reactions - 14)),
              ),
            ),
            Positioned(
              left: 12 + safe.left,
              right: 12 + safe.right,
              top: y + message + gap,
              height: list,
              child: Opacity(
                opacity: fade,
                child: Align(
                  alignment: side,
                  child: PopIn(
                    from: const Offset(0, -20),
                    scale: .4,
                    align: r.isMine ? Alignment.topRight : Alignment.topLeft,
                    child: SizedBox(
                      width: math.min(256 * math.max(1, MediaQuery.textScalerOf(context).scale(1)), page.width - 24),
                      child: Material(
                        color: l.raised,
                        elevation: 6,
                        shadowColor: Colors.black38,
                        borderRadius: BorderRadius.circular(28),
                        clipBehavior: Clip.antiAlias,
                        child: ListView(padding: EdgeInsets.zero, children: [for (final i in r.items) _item(l, i, line)]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _item(Look l, MenuItem i, double height) {
    final color = i.isRed ? l.warn : l.text;
    return InkWell(
      onTap: () => _close(i.job),
      child: SizedBox(
        height: height,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Row(
            spacing: 15,
            children: [
              Icon(i.icon, color: color, size: 23),
              Expanded(
                child: Text(
                  i.text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 17, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _reactions(Look l, double tall) => PopIn(
    from: const Offset(0, 24),
    scale: .3,
    align: r.isMine ? Alignment.bottomRight : Alignment.bottomLeft,
    child: Material(
      color: l.raised,
      elevation: 6,
      shadowColor: Colors.black38,
      borderRadius: BorderRadius.circular(32),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 7),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: _all
              ? SizedBox(
                  width: 8 * 42,
                  height: tall,
                  child: GridView.count(
                    padding: EdgeInsets.zero,
                    crossAxisCount: 8,
                    children: [
                      for (final (i, e) in [..._few, ..._many].indexed) _emoji(l, e, i < _few.length ? 0 : 8 * i, 40),
                    ],
                  ),
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 2,
                  children: [
                    // One picked from the larger set takes the first place.
                    for (final (i, e) in {?r.mine, ..._few}.take(6).indexed) _emoji(l, e, 60 + 38 * i, 50),
                    Press(
                      label: 'More reactions',
                      onTap: () => setState(() => _all = true),
                      child: SizedBox.square(dimension: 50, child: Icon(Icons.add, color: l.faint)),
                    ),
                  ],
                ),
        ),
      ),
    ),
  );

  Widget _emoji(Look l, String e, int delay, double size) => PopIn(
    delay: delay,
    from: const Offset(0, 22),
    scale: 0,
    turn: -.7,
    curve: bouncy,
    child: Press(
      label: r.mine == e ? 'Take back $e' : 'React with $e',
      onTap: () {
        HapticFeedback.lightImpact();
        _close(() => r.onReact(e));
      },
      child: Morph(
        r.mine == e ? const Petal(6, .1) : unchecked,
        color: r.mine == e ? r.hue : l.raised,
        size: size,
        child: ExcludeSemantics(
          child: Text(
            e,
            textScaler: TextScaler.noScaling,
            style: TextStyle(fontSize: size * .56, height: 1.2),
          ),
        ),
      ),
    ),
  );
}

/// Pops when [what] changes, and throws petals around it. Still at first, so
/// that scrolling does not set it off.
class Burst extends StatefulWidget {
  const Burst(this.what, {super.key, required this.color, required this.child});
  final String what;
  final Color color;
  final Widget child;

  @override
  State<Burst> createState() => _BurstState();
}

class _BurstState extends State<Burst> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 800), value: 1);

  void _go() => isCalm(context) ? null : _c.forward(from: 0);

  @override
  void didUpdateWidget(Burst old) {
    super.didUpdateWidget(old);
    if (old.what != widget.what && widget.what.isNotEmpty) _go();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.what.isEmpty
      ? const SizedBox.shrink()
      : AnimatedBuilder(
          animation: _c,
          child: widget.child,
          builder: (_, child) => CustomPaint(
            painter: _c.value < 1 ? _Petals(widget.color, _c.value) : null,
            child: Transform.scale(scale: bouncy.transform(_c.value), child: child),
          ),
        );
}

class _Petals extends CustomPainter {
  _Petals(this.color, this.t);
  final Color color;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final out = Curves.easeOutCubic.transform(t);
    for (var i = 0; i < 9; i++) {
      final a = i / 9 * 2 * math.pi + .3;
      final d = (16 + 34 * out) * (i.isEven ? 1 : .72);
      final r = (i.isEven ? 7.0 : 5.0) * (1 - t);
      canvas.drawPath(
        Petal.path(Rect.fromCircle(center: c + Offset(math.cos(a), math.sin(a)) * d, radius: r), Petal(4 + i % 3, .13), null, 1, t * 5),
        Paint()..color = i % 3 == 0 ? color : hues[i % hues.length],
      );
    }
  }

  @override
  bool shouldRepaint(_Petals o) => o.t != t || o.color != color;
}
