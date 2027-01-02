import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'code.dart';
import 'look.dart';
import 'motion.dart';
import 'settings.dart';
import 'setup.dart';
import 'store.dart';

/// On a new phone, from the first screen.
Future<void> startMove(BuildContext context, ChatStore s) => s.startArriving();

/// On the old phone, from the settings.
Future<void> moveAway(BuildContext context, ChatStore s) async {
  final ok = await confirm(
    context,
    'Move to a new phone?',
    'Your chats, photos, files, groups and username go to the new phone, and then they are erased here. '
        'You need both phones side by side, with internet. On the new one, open $appName and choose “Move from my old phone”.',
    'Start',
  );
  if (!ok || !context.mounted) return;
  final nav = Navigator.of(context);
  final pin = s.status?.hasPin ?? false ? await askPin(context, s) : '';
  if (pin == null || !nav.mounted) return;
  await nav.push(GrowRoute<void>(color: const Color(0xFF0B110E), builder: (_) => MoveOutPage(s, pin)));
}

String _mb(int bytes) => (bytes / (1 << 20)).toStringAsFixed(bytes < 10 << 20 ? 1 : 0);

/// How far it is, as a ring. Without files it only turns.
class _Ring extends StatelessWidget {
  const _Ring(this.move);
  final MeshMove? move;

  @override
  Widget build(BuildContext context) {
    final m = move;
    final part = m == null || m.total == 0 || m.step != MeshMoveStep.moving ? null : (m.done / m.total).clamp(0.0, 1.0);
    return Stack(
      alignment: Alignment.center,
      children: [
        const Cluster(size: 180),
        SizedBox.square(
          dimension: 290,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: part ?? 0),
            duration: const Duration(milliseconds: 900),
            curve: Curves.easeOutCubic,
            builder: (_, v, _) => CircularProgressIndicator(
              value: part == null ? null : v,
              strokeWidth: 12,
              strokeCap: StrokeCap.round,
              color: sun,
              backgroundColor: const Color(0xFF24302B),
              semanticsLabel: 'Moving',
            ),
          ),
        ),
      ],
    );
  }
}

String _far(ChatStore s) {
  final m = s.status?.move;
  final files = m != null && m.total > 0 && m.step == MeshMoveStep.moving ? '${_mb(m.done)} of ${_mb(m.total)} MB. ' : '';
  return '${files}Keep $appName open on both phones.';
}

/// What to check when nothing moves.
String? _slow(ChatStore s) {
  if (s.status?.move?.isStuck ?? false) return 'This phone may be full. Make some room, then close $appName and open it again.';
  if (!(s.status?.isOnline ?? true)) return 'This phone has no internet. It goes on by itself once it is back.';
  return s.isMoveSlow ? 'Nothing has come through for a while. Check that both phones have internet and $appName open.' : null;
}

/// On the new phone: shows a code, scans the answer, and takes everything over.
class NewPhonePage extends StatefulWidget {
  const NewPhonePage(this.store, {super.key});
  final ChatStore store;

  @override
  State<NewPhonePage> createState() => _NewPhonePageState();
}

class _NewPhonePageState extends State<NewPhonePage> {
  String? _code, _error;
  bool _scans = false, _working = false;
  var _catcher = CodeCatcher();

  ChatStore get s => widget.store;

  @override
  void initState() {
    super.initState();
    if (s.status?.move != null) return;
    s.mesh.moveIn().then(
      (c) => mounted ? setState(() => _code = c) : null,
      onError: (Object _) => mounted ? setState(() => _error = 'Could not make a code.') : null,
    );
  }

  Future<void> _seen(String piece) async {
    if (_working) return;
    final before = _catcher.have;
    final code = _catcher.add(piece);
    if (code == null) {
      if (_catcher.have != before) setState(() {});
      return;
    }
    _working = true;
    _catcher = CodeCatcher();
    try {
      await s.scanOld(code);
      HapticFeedback.heavyImpact();
    } on MeshException {
      if (mounted) setState(() => _error = 'That is not the answer to this phone’s code. Scan what your old phone shows now.');
    } finally {
      _working = false;
    }
  }

  Future<void> _startOver() async {
    final ok = await confirm(
      context,
      'Give up this move?',
      'Your old phone may have handed everything over already. If it says “Almost done”, giving up here erases your chats for good.',
      'Give up',
    );
    if (ok) await s.wipe();
  }

  @override
  Widget build(BuildContext context) {
    final m = s.status?.move;
    if (m == null || m.step == MeshMoveStep.shows) {
      return CodeStage(
        code: _code,
        isScanning: _scans,
        onSeen: _seen,
        onRefused: () => setState(() {
          _scans = false;
          _error = noCamera;
        }),
        title: _scans ? 'Point at your old phone' : 'Scan this with your old phone',
        note: _scans ? _catcher.note : 'On your old phone: Settings, Move to a new phone. Then scan what it shows.',
        error: _error,
        icon: _scans ? Icons.qr_code : Icons.qr_code_scanner,
        button: _scans ? 'Show this phone’s code' : 'Scan my old phone',
        onButton: () => setState(() {
          _scans = !_scans;
          _error = null;
        }),
        onBack: s.wipe,
      );
    }
    final isLast = m.step == MeshMoveStep.last;
    return CodeStage(
      code: null,
      isScanning: false,
      onSeen: _seen,
      onRefused: () {},
      middle: _Ring(m),
      title: isLast ? 'Almost done' : 'Your chats are coming',
      note: _far(s),
      error: _slow(s),
      icon: Icons.close,
      // Nothing is lost before the last step.
      button: !isLast
          ? 'Cancel'
          : s.isMoveSlow
          ? 'Give up'
          : null,
      onButton: isLast ? _startOver : s.wipe,
      onBack: isLast ? null : s.wipe,
    );
  }
}

/// On the old phone: scans the new one's code and shows the answer.
class MoveOutPage extends StatefulWidget {
  const MoveOutPage(this.store, this.pin, {super.key});
  final ChatStore store;
  final String pin;

  @override
  State<MoveOutPage> createState() => _MoveOutPageState();
}

class _MoveOutPageState extends State<MoveOutPage> {
  String? _answer, _error;
  bool _working = false;
  var _catcher = CodeCatcher();

  ChatStore get s => widget.store;

  @override
  void dispose() {
    // Once the new phone is there, the move has its own page.
    if (_answer != null && s.status?.move?.step == MeshMoveStep.shows) s.cancelMove().ignore();
    super.dispose();
  }

  Future<void> _seen(String piece) async {
    if (_working || _answer != null) return;
    final before = _catcher.have;
    final code = _catcher.add(piece);
    if (code == null) {
      if (_catcher.have != before) setState(() {});
      return;
    }
    _working = true;
    _catcher = CodeCatcher();
    try {
      final answer = await s.moveOut(widget.pin, code);
      HapticFeedback.heavyImpact();
      if (mounted) setState(() => _answer = answer);
    } on MeshException catch (e) {
      if (mounted) {
        setState(
          () => _error = switch (e.code) {
            'NoRelay' => 'This needs the internet. Set the internet relay in Settings first.',
            'BadCard' => 'That is not a new phone’s code. On the new phone, choose “Move from my old phone”.',
            _ => 'That did not work. Go back and start again.',
          },
        );
      }
    } finally {
      _working = false;
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: s,
    builder: (context, _) {
      final isOver = _answer != null && s.status != null && s.status!.move == null;
      return CodeStage(
        code: isOver ? null : _answer,
        isScanning: _answer == null,
        onSeen: _seen,
        onRefused: () => setState(() => _error = noCamera),
        middle: isOver ? const Cluster(size: 200) : null,
        title: isOver
            ? 'This code ran out'
            : _answer == null
            ? 'Point at the new phone'
            : 'Now scan this with the new phone',
        note: isOver
            ? 'Nothing was moved. Go back and start again.'
            : _answer == null
            ? _catcher.note
            : 'Show it to nobody else. It starts by itself.',
        error: _error ?? (s.status?.isOnline ?? true ? null : 'This phone has no internet. Connect it first.'),
        icon: Icons.close,
        button: isOver ? 'Back' : 'Cancel',
        onButton: () => Navigator.pop(context),
      );
    },
  );
}

/// The old phone, while it hands everything over.
class OldPhonePage extends StatelessWidget {
  const OldPhonePage(this.store, {super.key});
  final ChatStore store;

  @override
  Widget build(BuildContext context) {
    final s = store, m = s.status?.move;
    final isSent = m?.step == MeshMoveStep.sent, isLast = isSent || m?.step == MeshMoveStep.last;
    return CodeStage(
      code: null,
      isScanning: false,
      onSeen: (_) {},
      onRefused: () {},
      middle: _Ring(m),
      title: isLast ? 'Almost done' : 'Moving to your new phone',
      note: isLast ? 'The new phone has everything. This one erases itself once the new one says it worked.' : _far(s),
      error: _slow(s),
      icon: isLast ? Icons.delete_outline : Icons.close,
      button: !isLast
          ? 'Cancel'
          : isSent && s.isMoveSlow
          ? 'Erase this phone'
          : null,
      onButton: () async {
        if (!isLast) {
          try {
            return await s.cancelMove();
          } on MeshException {
            // It was faster.
            return;
          }
        }
        final ok = await confirm(
          context,
          'Erase this phone?',
          'Only do this if your chats are open on the new phone. Until then, this phone holds the last piece it needs.',
          'Erase',
        );
        if (ok) await s.wipe();
      },
    );
  }
}

/// The new phone, once everything is there.
class ArrivedPage extends StatefulWidget {
  const ArrivedPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<ArrivedPage> createState() => _ArrivedPageState();
}

class _ArrivedPageState extends State<ArrivedPage> {
  ChatStore get s => widget.store;

  Future<void> _face() async {
    final pin = await askPin(context, s, title: 'Your PIN, the same as before');
    if (pin != null && await s.turnOnFace(pin)) s.finishSetup();
  }

  @override
  Widget build(BuildContext context) {
    final b = s.biometrics, hasPin = s.status?.hasPin ?? false;
    final offers = b != null && !b.isOn && hasPin;
    return Scaffold(
      body: SafeArea(
        child: Say(
          picture: const Cluster(size: 210),
          title: 'It’s all here',
          text:
              'Your people, groups, chats and files moved over, and your old phone is being erased. '
              '${hasPin ? 'Your PIN is the same. ' : ''}Nobody you write with has to do anything.\n\n'
              'Your face or finger${hasPin ? ', a decoy PIN' : ''} and the language for voice notes stay with a phone. Set them again if you used them.',
          buttons: [
            if (offers)
              FilledButton.icon(
                onPressed: _face,
                icon: Icon(faceIcon(b)),
                label: Text(b.name.startsWith('Face or') ? 'Open with a face or finger' : 'Open with ${b.name}'),
              ),
            offers
                ? TextButton(onPressed: s.finishSetup, child: const Text('Open my chats'))
                : FilledButton(onPressed: s.finishSetup, child: const Text('Open my chats')),
          ],
        ),
      ),
    );
  }
}
