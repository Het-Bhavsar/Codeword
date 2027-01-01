import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'motion.dart';

const appName = 'Codeword';

/// Used until the person sets another one or none. It can't read messages, but
/// it sees internet addresses and times.
const homeRelay = String.fromEnvironment('RELAY', defaultValue: 'https://relay-production-fcc176c9.up.railway.app');

/// The username server. Without one there are no usernames in the app.
const homeNames = String.fromEnvironment('NAMES', defaultValue: 'https://names-production-93913073.up.railway.app');

/// Countries without usernames, as in `NAMES_OFF_IN=IN,XX`. It goes by the
/// region set on the phone, which anyone can change.
final namesOffIn = const String.fromEnvironment('NAMES_OFF_IN').split(',').toSet();

/// Sending through Tor is built, and off until it was tried on a real phone.
const hasTor = bool.fromEnvironment('TOR');

const ink = Color(0xFF15211C);

/// The app's own colours, for light and dark. People bring their own, see [hueFor].
class Look extends ThemeExtension<Look> {
  const Look({
    required this.page,
    required this.raised,
    required this.text,
    required this.faint,
    required this.line,
    required this.warn,
    required this.tint,
  });

  final Color page, raised, text, faint, line, warn;

  /// How much of a person's colour their chat takes on.
  final double tint;

  static const light = Look(
    page: Color(0xFFEEF2F0),
    raised: Color(0xFFFFFFFF),
    text: ink,
    faint: Color(0xFF4C5B54),
    line: Color(0xFFD5DEDA),
    warn: Color(0xFFB3261E),
    tint: .22,
  );
  static const dark = Look(
    page: Color(0xFF111916),
    raised: Color(0xFF22302A),
    text: Color(0xFFEAF2EE),
    faint: Color(0xFFA3B3AC),
    line: Color(0xFF33443D),
    warn: Color(0xFFFF9A91),
    tint: .13,
  );

  static Look of(BuildContext context) => Theme.of(context).extension<Look>()!;

  /// The same look in someone's colour.
  Look tinted(Color hue) => Look(
    page: Color.lerp(page, hue, tint)!,
    raised: this == dark ? Color.lerp(const Color(0xFF2B3330), hue, .15)! : raised,
    text: text,
    faint: this == dark ? Color.lerp(faint, text, .3)! : faint,
    line: Color.lerp(line, hue, tint)!,
    warn: warn,
    tint: tint,
  );

  @override
  Look copyWith() => this;
  @override
  Look lerp(Look? other, double t) => t < 0.5 || other == null ? this : other;
}

/// Only for drawing screenshots, where the phone's own fonts are missing.
List<String>? shotFallback;

/// Everything below is in the colour of one person or group.
class Tinted extends StatelessWidget {
  const Tinted(this.hue, {super.key, required this.child});
  final Color hue;
  final Widget child;

  @override
  Widget build(BuildContext context) => Theme(data: themeFor(Theme.brightnessOf(context), hue), child: child);
}

ThemeData themeFor(Brightness b, [Color? hue]) {
  final isLight = b == Brightness.light;
  final plain = isLight ? Look.light : Look.dark;
  final l = hue == null ? plain : plain.tinted(hue);
  final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF2CC27C), brightness: b).copyWith(
    primary: l.text,
    onPrimary: isLight ? Colors.white : ink,
    surface: l.page,
    onSurface: l.text,
    onSurfaceVariant: l.faint,
    surfaceContainerLow: l.raised,
    surfaceContainerHigh: l.raised,
    error: l.warn,
  );
  const family = 'Gabarito';
  return ThemeData(
    fontFamily: family,
    fontFamilyFallback: shotFallback,
    colorScheme: scheme,
    scaffoldBackgroundColor: l.page,
    extensions: [l],
    splashFactory: InkSparkle.splashFactory,
    dividerTheme: DividerThemeData(color: l.line, thickness: 0.7, space: 0.7),
    appBarTheme: AppBarTheme(
      backgroundColor: l.page,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      titleTextStyle: TextStyle(
        fontFamily: family,
        fontFamilyFallback: shotFallback,
        fontSize: 24,
        fontWeight: FontWeight.w700,
        color: l.text,
      ),
      systemOverlayStyle: isLight ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: l.raised,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(34))),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: l.raised,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(32)),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: l.text,
      contentTextStyle: TextStyle(fontFamily: family, fontFamilyFallback: shotFallback, fontSize: 15.5, color: l.page),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
    ),
    listTileTheme: ListTileThemeData(
      titleTextStyle: TextStyle(fontFamily: family, fontFamilyFallback: shotFallback, fontSize: 17, color: l.text),
      subtitleTextStyle: TextStyle(fontFamily: family, fontFamilyFallback: shotFallback, fontSize: 14.5, color: l.faint),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: l.raised,
      hintStyle: TextStyle(color: l.faint),
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(28), borderSide: BorderSide.none),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(58),
        textStyle: TextStyle(fontFamily: family, fontFamilyFallback: shotFallback, fontSize: 18, fontWeight: FontWeight.w700),
        shape: const StadiumBorder(),
      ),
    ),
  );
}

/// All bright enough for [ink] on top.
const hues = [
  Color(0xFFFF8DB4), Color(0xFF5BAEFF), Color(0xFF35C884), Color(0xFFFFB43A), //
  Color(0xFFFF875C), Color(0xFF4FD0D6), Color(0xFFB9D94A),
];

/// Contacts have small numbers, so the first seven all differ.
Color hueFor(int seed) => hues[seed % hues.length];

/// A letter on the person's own shape: petals once they were checked face to
/// face, a plain circle until then. Groups are a soft square.
class Avatar extends StatelessWidget {
  const Avatar(this.name, {super.key, required this.seed, this.size = 52, this.isGroup = false, this.isChecked = false, this.picture});

  final String name;
  final int seed;
  final double size;
  final bool isGroup, isChecked;

  /// Sits inside the person's shape, with their colour around it.
  final ui.Image? picture;

  Petal get _shape => isGroup
      ? groupShape
      : isChecked
      ? checkedShape(seed)
      : unchecked;

  @override
  Widget build(BuildContext context) => picture == null
      ? _letter(context)
      : SizedBox.square(
          dimension: size,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Morph(_shape, color: hueFor(seed), size: size),
              Padding(
                padding: EdgeInsets.all((size * .045).clamp(1.5, 6)),
                child: InShape(
                  _shape,
                  child: RawImage(image: picture, fit: BoxFit.cover, filterQuality: FilterQuality.medium),
                ),
              ),
              if (isChecked && !isGroup) Semantics(label: 'Checked'),
            ],
          ),
        );

  Widget _letter(BuildContext context) => Morph(
    _shape,
    color: hueFor(seed),
    size: size,
    child: Text(
      name.trim().isEmpty ? '' : name.trim().characters.first.toUpperCase(),
      semanticsLabel: isChecked && !isGroup ? 'Checked' : '',
      textScaler: TextScaler.noScaling,
      style: TextStyle(color: ink, fontSize: size * .38, height: 1.1, fontWeight: FontWeight.w700),
    ),
  );
}

/// Cuts its child to a shape. [spin] turns only the shape.
class InShape extends StatelessWidget {
  const InShape(this.shape, {super.key, this.spin = 0, required this.child});
  final Petal shape;
  final double spin;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipPath(clipper: _Cut(shape, spin), child: child);
}

class _Cut extends CustomClipper<Path> {
  _Cut(this.shape, this.spin);
  final Petal shape;
  final double spin;

  @override
  Path getClip(Size size) => Petal.path(Offset.zero & size, shape, null, 1, spin);

  @override
  bool shouldReclip(_Cut o) => o.shape != shape || o.spin != spin;
}

/// A round button on a raised circle.
class RoundButton extends StatelessWidget {
  const RoundButton(this.icon, {super.key, required this.tooltip, required this.onTap, this.size = 48, this.color, this.isDim = false});

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final double size;
  final Color? color;
  final bool isDim;

  @override
  Widget build(BuildContext context) => Press(
    tooltip: tooltip,
    onTap: onTap,
    child: Container(
      width: size,
      height: size,
      decoration: BoxDecoration(shape: BoxShape.circle, color: color ?? Look.of(context).raised),
      child: Icon(
        icon,
        size: size * .48,
        color: Look.of(context).text.withValues(alpha: onTap == null || isDim ? .45 : 1),
      ),
    ),
  );
}

/// Three people, as shapes. Also the app's icon.
class Cluster extends StatelessWidget {
  const Cluster({super.key, this.size = 120, this.isStill = false});
  final double size;
  final bool isStill;

  @override
  Widget build(BuildContext context) {
    Widget one(double x, double y, double d, Petal p, Color c, int delay) => Positioned(
      left: x * size,
      top: y * size,
      child: PopIn(
        isOn: !isStill,
        delay: delay,
        scale: 0,
        turn: -2,
        curve: bouncy,
        child: Morph(p, color: c, size: d * size),
      ),
    );
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          children: [
            one(.0, .13, .56, const Petal(6, .1, .2), hues[0], 0),
            one(.57, .03, .42, unchecked, hues[1], 90),
            one(.47, .5, .46, const Petal(4, .14, .4), hues[2], 180),
          ],
        ),
      ),
    );
  }
}

/// The page for adding people is this yellow, by day and by night.
const sun = Color(0xFFFFD23F);

ThemeData sunTheme() {
  final t = themeFor(Brightness.light);
  return t.copyWith(
    scaffoldBackgroundColor: sun,
    appBarTheme: t.appBarTheme.copyWith(backgroundColor: sun),
  );
}

const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String clock(BuildContext context, DateTime t) =>
    MaterialLocalizations.of(context)
        .formatTimeOfDay(TimeOfDay.fromDateTime(t), alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context));

String dayName(DateTime t, DateTime now) {
  final gap = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(t.year, t.month, t.day)).inDays;
  if (gap == 0) return 'Today';
  if (gap == 1) return 'Yesterday';
  if (gap > 1 && gap < 7) return _days[t.weekday - 1];
  return '${t.day} ${_months[t.month - 1]}${t.year == now.year ? '' : ' ${t.year}'}';
}

void toast(BuildContext context, String text) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(
    SnackBar(
      content: Text(text),
      behavior: SnackBarBehavior.floating,
      // Clear of the message box.
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 92),
    ),
  );

Future<bool> confirm(BuildContext context, String title, String body, String action) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action, style: TextStyle(color: Look.of(context).warn)),
          ),
        ],
      ),
    ) ??
    false;
