import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

const appName = 'Mesh';

/// The app's own colours, for light and dark.
class Look extends ThemeExtension<Look> {
  const Look({
    required this.page,
    required this.raised,
    required this.mine,
    required this.onMine,
    required this.theirs,
    required this.onTheirs,
    required this.faint,
    required this.line,
    required this.seen,
    required this.warn,
  });

  final Color page, raised, mine, onMine, theirs, onTheirs, faint, line, seen, warn;

  static const light = Look(
    page: Color(0xFFFFFFFF),
    raised: Color(0xFFF1F5F5),
    mine: Color(0xFF0F7380),
    onMine: Color(0xFFFFFFFF),
    theirs: Color(0xFFEDF1F2),
    onTheirs: Color(0xFF10191B),
    faint: Color(0xFF5C6B6E),
    line: Color(0xFFE0E6E7),
    seen: Color(0xFFFFD166),
    warn: Color(0xFFB3261E),
  );
  static const dark = Look(
    page: Color(0xFF0C1214),
    raised: Color(0xFF182124),
    mine: Color(0xFF12606B),
    onMine: Color(0xFFFFFFFF),
    theirs: Color(0xFF1D282B),
    onTheirs: Color(0xFFE8EEEF),
    faint: Color(0xFF93A3A6),
    line: Color(0xFF253135),
    seen: Color(0xFFFFD166),
    warn: Color(0xFFFF8A80),
  );

  static Look of(BuildContext context) => Theme.of(context).extension<Look>()!;

  @override
  Look copyWith() => this;
  @override
  Look lerp(Look? other, double t) => t < 0.5 || other == null ? this : other;
}

/// Only for drawing screenshots, where the phone's own fonts are missing.
({String family, List<String> fallback})? shotFonts;

ThemeData themeFor(Brightness b) {
  final l = b == Brightness.light ? Look.light : Look.dark;
  final accent = b == Brightness.light ? l.mine : const Color(0xFF58C3D0);
  final scheme = ColorScheme.fromSeed(seedColor: l.mine, brightness: b).copyWith(
    primary: accent,
    onPrimary: b == Brightness.light ? Colors.white : const Color(0xFF06282D),
    surface: l.page,
    onSurface: l.onTheirs,
    onSurfaceVariant: l.faint,
    error: l.warn,
  );
  return ThemeData(
    fontFamily: shotFonts?.family,
    fontFamilyFallback: shotFonts?.fallback,
    colorScheme: scheme,
    scaffoldBackgroundColor: l.page,
    extensions: [l],
    dividerTheme: DividerThemeData(color: l.line, thickness: 0.7, space: 0.7),
    appBarTheme: AppBarTheme(
      backgroundColor: l.page,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      systemOverlayStyle: b == Brightness.light ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light,
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: l.raised,
      hintStyle: TextStyle(color: l.faint),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(50),
        textStyle: TextStyle(fontFamily: shotFonts?.family, fontSize: 16, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
    ),
  );
}

const _tints = [
  Color(0xFF0F7380), Color(0xFF7A4FA3), Color(0xFFB4532A), Color(0xFF2F7D4F), Color(0xFF3B62B5), Color(0xFFA83A62), //
];

Color tintFor(String name) => _tints[name.codeUnits.fold(0, (a, b) => a + b) % _tints.length];

/// Initials on a colour, with a ring while the person is in Bluetooth range.
class Avatar extends StatelessWidget {
  const Avatar(this.name, {super.key, this.size = 52, this.isGroup = false, this.isNearby = false});

  final String name;
  final double size;
  final bool isGroup;
  final bool isNearby;

  @override
  Widget build(BuildContext context) {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final initials = words.take(2).map((w) => w.characters.first.toUpperCase()).join();
    final tint = tintFor(name);
    return Container(
      width: size,
      height: size,
      padding: EdgeInsets.all(isNearby ? 2.5 : 0),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: isNearby ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2) : null,
      ),
      child: CircleAvatar(
        backgroundColor: tint,
        child: isGroup
            ? Icon(Icons.group, color: Colors.white, size: size * 0.5)
            : Text(
                initials,
                textScaler: TextScaler.noScaling,
                style: TextStyle(color: Colors.white, fontSize: size * 0.34, fontWeight: FontWeight.w600),
              ),
      ),
    );
  }
}

const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String clock(BuildContext context, DateTime t) => MaterialLocalizations.of(context).formatTimeOfDay(
  TimeOfDay.fromDateTime(t),
  alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
);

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
      content: Text(text), behavior: SnackBarBehavior.floating,
      // Clear of the message box.
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 76),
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
