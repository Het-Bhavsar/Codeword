import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'home.dart';
import 'look.dart';
import 'motion.dart';
import 'names.dart';
import 'people.dart';
import 'phone.dart';
import 'server.dart';
import 'store.dart';

/// Codes are about 230 characters, and fit one picture. A longer one is shown
/// as a few simple pictures, over and over.
const _piece = 300;

List<String> cutCode(String code) {
  final n = (code.length / _piece).ceil();
  final tag = code.codeUnits.fold(7, (h, c) => (h * 31 + c) & 0xFFFFFF).toRadixString(36);
  return [for (var i = 0; i < n; i++) 'MC1/$tag/$i/$n/${code.substring(i * _piece, math.min((i + 1) * _piece, code.length))}'];
}

/// Collects the pieces in any order.
class CodeCatcher {
  String? _tag;
  int of = 0;
  final _got = <int, String>{};
  int get have => _got.length;
  String get note => have == 0 ? 'Hold your phone steady, a hand away.' : 'Hold still. $have of $of';

  /// The whole code once it is complete.
  String? add(String seen) {
    final m = RegExp(r'^MC1/([a-z0-9]{1,8})/(\d{1,2})/(\d{1,2})/([\w:-]+)$').firstMatch(seen);
    if (m == null) return null;
    final i = int.parse(m[2]!), n = int.parse(m[3]!);
    if (i >= n) return null;
    if (m[1] != _tag || n != of) {
      _tag = m[1];
      of = n;
      _got.clear();
    }
    _got[i] = m[4]!;
    if (_got.length < n) return null;
    final all = [for (var k = 0; k < n; k++) _got[k]!].join();
    return cutCode(all).first.split('/')[1] == _tag ? all : null;
  }
}

/// Finds the code in a pasted message, whatever was written around it.
String findCode(String text) => RegExp(r'mesh1:[\w-]{100,}').firstMatch(text)?[0] ?? text.trim();

class MovingCode extends StatefulWidget {
  const MovingCode(this.code, {super.key, this.size = 262});
  final String code;
  final double size;

  @override
  State<MovingCode> createState() => _MovingCodeState();
}

class _MovingCodeState extends State<MovingCode> {
  late List<String> _parts = cutCode(widget.code);
  int _i = 0;
  late final Timer _t = Timer.periodic(const Duration(milliseconds: 220), (_) => setState(() => _i = (_i + 1) % _parts.length));

  @override
  void initState() {
    super.initState();
    _t.isActive;
  }

  @override
  void didUpdateWidget(MovingCode old) {
    super.didUpdateWidget(old);
    if (old.code != widget.code) {
      _parts = cutCode(widget.code);
      _i = 0;
    }
  }

  @override
  void dispose() {
    _t.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => QrCodeView(_parts[_i], size: widget.size);
}

/// Two people side by side: one shows, the other scans, then the other way round.
class TogetherPage extends StatefulWidget {
  const TogetherPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<TogetherPage> createState() => _TogetherPageState();
}

class _TogetherPageState extends State<TogetherPage> {
  String? _code, _error;
  int? _added;
  bool _scans = false, _working = false;
  var _catcher = CodeCatcher();

  @override
  void initState() {
    super.initState();
    widget.store.mesh.invite().then(
      (c) => mounted && _added == null ? setState(() => _code = c) : null,
      onError: (Object _) => mounted ? setState(() => _error = 'Could not make a code.') : null,
    );
  }

  Future<void> _seen(String piece) async {
    if (_working) return;
    if (serverIn(piece) != null) return setState(() => _error = aServer);
    final before = _catcher.have;
    final code = _catcher.add(piece);
    if (code == null) {
      if (_catcher.have != before) {
        HapticFeedback.selectionClick();
        setState(() {});
      }
      return;
    }
    _working = true;
    _catcher = CodeCatcher();
    try {
      final r = await widget.store.useCode(code);
      // Seen on their own screen, so nobody can be in between.
      await widget.store.setChecked(r.contact, true);
      HapticFeedback.heavyImpact();
      if (!mounted) return;
      if (r.answer == null) return _done(r.contact);
      setState(() {
        _added = r.contact;
        _code = r.answer;
        _scans = false;
        _error = null;
      });
    } on MeshException {
      if (mounted) setState(() => _error = 'That code did not work. It may be used already. Ask them to open a new one.');
    } finally {
      _working = false;
    }
  }

  void _done(int contact) {
    final s = widget.store;
    final nav = Navigator.of(context)..pop();
    toast(nav.context, '${s.nameOf(contact)} added and checked');
    openChat(nav.context, s, s.chatWith(contact: contact));
  }

  @override
  Widget build(BuildContext context) {
    final name = widget.store.nameOf(_added);
    return CodeStage(
      code: _code,
      isScanning: _scans,
      onSeen: _seen,
      onRefused: () => setState(() {
        _scans = false;
        _error = noCamera;
      }),
      title: _scans
          ? 'Point at their code'
          : _added != null
          ? '$name is added. Now they scan you'
          : 'Let them scan this',
      error: _error,
      note: _scans
          ? _catcher.note
          : _added != null
          ? 'Keep this open until their phone says it worked.'
          : 'Then scan theirs, and you’re both checked.',
      icon: _added != null
          ? Icons.check
          : _scans
          ? Icons.qr_code
          : Icons.qr_code_scanner,
      button: _added != null
          ? 'It worked on theirs'
          : _scans
          ? 'Show my code'
          : 'Scan their code',
      onButton: () => _added != null
          ? _done(_added!)
          : setState(() {
              _scans = !_scans;
              _error = null;
            }),
    );
  }
}

const noCamera = 'No access to the camera. Allow it in your phone’s settings.';

/// A dark page that shows a moving code or the camera.
class CodeStage extends StatelessWidget {
  const CodeStage({
    super.key,
    required this.code,
    required this.isScanning,
    required this.onSeen,
    required this.onRefused,
    required this.title,
    required this.note,
    this.icon,
    this.button,
    this.onButton,
    this.error,
    this.middle,
    this.onBack,
  });
  final String? code, error;
  final bool isScanning;
  final void Function(String piece) onSeen;
  final VoidCallback onRefused;
  final VoidCallback? onButton;
  final String title, note;
  final String? button;
  final IconData? icon;

  /// Instead of a code or the camera.
  final Widget? middle;

  /// For a page with nothing behind it.
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF0B110E),
    appBar: AppBar(
      backgroundColor: Colors.transparent,
      foregroundColor: Colors.white,
      leading: onBack == null ? null : IconButton(tooltip: 'Cancel', icon: const Icon(Icons.close), onPressed: onBack),
    ),
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, room) => Center(
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        // On a small phone the code gives way to the words.
                        SizedBox.square(
                          dimension: (room.maxHeight - MediaQuery.textScalerOf(context).scale(142)).clamp(210, 322),
                          child: FittedBox(
                            child: SizedBox.square(
                              dimension: 322,
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  if (middle != null)
                                    middle!
                                  else if (isScanning)
                                    InShape(
                                      const Petal(12, .035),
                                      child: SizedBox.square(dimension: 318, child: Phone.on.scanner(onSeen, onRefused)),
                                    )
                                  else if (code != null)
                                    PopIn(
                                      key: ValueKey(code),
                                      scale: .2,
                                      turn: -.5,
                                      curve: bouncy,
                                      child: ClipRRect(borderRadius: BorderRadius.circular(30), child: MovingCode(code!)),
                                    ),
                                  if (isScanning && middle == null)
                                    const IgnorePointer(child: Morph(Petal(12, .035), color: sun, size: 322, stroke: 7)),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 24),
                        Text(
                          title,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Colors.white, fontSize: 28, height: 1.15, fontWeight: FontWeight.w800),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          error ?? note,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: error == null ? const Color(0xFFC9D6D0) : sun, fontSize: 17, height: 1.35),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (button != null)
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: sun, foregroundColor: ink),
                onPressed: onButton,
                icon: Icon(icon),
                label: Text(button!),
              ),
          ],
        ),
      ),
    ),
  );
}

/// How to add someone: side by side, or from afar.
class WaysPage extends StatelessWidget {
  const WaysPage(this.store, {super.key});
  final ChatStore store;

  @override
  Widget build(BuildContext context) {
    void go(Widget page) => Navigator.of(context).pushReplacement(
      GrowRoute<void>(
        from: placeOf(context),
        color: sun,
        builder: (_) => Theme(data: sunTheme(), child: page),
      ),
    );
    Widget card(IconData i, Color c, Color back, Color front, String title, String text, Widget page, double tall) => Press(
      label: title,
      onTap: () => go(page),
      child: Container(
        width: double.infinity,
        constraints: BoxConstraints(minHeight: tall),
        padding: const EdgeInsets.all(26),
        decoration: BoxDecoration(color: back, borderRadius: BorderRadius.circular(38)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Morph(
              const Petal(6, .1),
              color: c,
              size: 88,
              child: Icon(i, color: ink, size: 44),
            ),
            const SizedBox(height: 20),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(fontSize: 30, height: 1.14, fontWeight: FontWeight.w800, color: front),
                ),
                const SizedBox(height: 6),
                Text(text, style: TextStyle(fontSize: 17, height: 1.35, color: front.withValues(alpha: .8))),
              ],
            ),
          ],
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Add someone')),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            children: [
              card(
                Icons.qr_code_scanner,
                sun,
                ink,
                Colors.white,
                'You’re together',
                'Scan each other’s phones. They start out checked, so nobody can slip in between.',
                TogetherPage(store),
                (box.maxHeight - 36) * .55,
              ),
              const SizedBox(height: 12),
              if (store.names.isOn) ...[
                card(
                  Icons.alternate_email,
                  hues[5],
                  const Color(0xFFFFE88F),
                  ink,
                  'By username',
                  'If they told you theirs. They have to say yes first.',
                  FindPage(store),
                  0,
                ),
                const SizedBox(height: 12),
              ],
              card(
                Icons.send,
                hues[4],
                Colors.white,
                ink,
                'They’re far away',
                'Send a code through any app. It works once. Compare safety numbers later.',
                AddPage(store),
                (box.maxHeight - 36) * .45,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
