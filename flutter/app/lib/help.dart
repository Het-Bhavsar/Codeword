import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'look.dart';
import 'motion.dart';
import 'people.dart' show Notice;
import 'store.dart';

const alarm = Color(0xFFFF875C);

/// What is wrong. The engine sends the place in this list, so only add at the end.
const _reasons = [
  ('Hurt or sick', 'is hurt or sick'),
  ('Fire', 'sees a fire'),
  ('Trapped', 'is trapped'),
  ('In danger', 'is in danger'),
  ('Need water or food', 'needs water or food'),
  ('Someone is missing', 'is looking for someone'),
];

ThemeData _alarmTheme() {
  final t = themeFor(Brightness.light);
  return t.copyWith(
    scaffoldBackgroundColor: alarm,
    appBarTheme: t.appBarTheme.copyWith(backgroundColor: alarm, foregroundColor: ink),
  );
}

Future<void> openHelp(BuildContext context, ChatStore store) => Navigator.of(context).push(
  GrowRoute<void>(
    color: alarm,
    builder: (_) => Theme(data: _alarmTheme(), child: HelpPage(store)),
  ),
);

/// Calls for help, and shows who is coming once that is done.
class HelpPage extends StatefulWidget {
  const HelpPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<HelpPage> createState() => _HelpPageState();
}

class _HelpPageState extends State<HelpPage> with SingleTickerProviderStateMixin {
  late final _hold = AnimationController(vsync: this, duration: const Duration(seconds: 3))
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed) _call();
    });
  final _place = TextEditingController();
  int _reason = 0;
  bool _busy = false;

  ChatStore get s => widget.store;

  @override
  void dispose() {
    _hold.dispose();
    _place.dispose();
    super.dispose();
  }

  Future<void> _call() async {
    HapticFeedback.heavyImpact();
    await _run(() => s.callForHelp(_reason, _place.text.trim()));
    if (mounted) _hold.value = 0;
  }

  Future<void> _run(Future<void> Function() job) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await job();
    } on MeshException catch (e) {
      if (mounted) toast(context, 'That did not work (${e.code}).');
    }
    if (mounted) setState(() => _busy = false);
  }

  void _let() {
    if (_hold.isAnimating) _hold.reverse();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: s,
    builder: (context, _) {
      final mine = s.myHelp;
      return Scaffold(
        appBar: AppBar(),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight - 20),
                child: Column(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: mine == null ? _ask() : _going(mine)),
              ),
            ),
          ),
        ),
      );
    },
  );

  List<Widget> _ask() => [
    Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Call for help nearby',
          style: TextStyle(fontSize: 38, height: 1.05, fontWeight: FontWeight.w800, color: ink),
        ),
        const SizedBox(height: 10),
        const Text(
          'Call your emergency number first if you can. This reaches only phones with $appName in Bluetooth range, and the phones near those.',
          style: TextStyle(fontSize: 17, height: 1.35, color: ink),
        ),
        const SizedBox(height: 18),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (i, (name, _)) in _reasons.indexed)
              Press(
                onTap: () => setState(() => _reason = i),
                child: AnimatedContainer(
                  duration: ms(context, 200),
                  padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 12),
                  decoration: BoxDecoration(color: i == _reason ? ink : const Color(0x40FFFFFF), borderRadius: BorderRadius.circular(25)),
                  child: Text(
                    name,
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: i == _reason ? Colors.white : ink),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _place,
          maxLength: 120,
          style: const TextStyle(color: ink, fontSize: 18),
          decoration: const InputDecoration(
            hintText: 'Where are you?',
            counterText: '',
            filled: true,
            fillColor: Color(0x40FFFFFF),
            hintStyle: TextStyle(color: Color(0xB3121512)),
          ),
        ),
      ],
    ),
    Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Semantics(
        button: true,
        label: 'Call for help',
        // A screen reader cannot hold, so it gets a question instead.
        onTap: _busy
            ? null
            : () async {
                if (await confirm(context, 'Call for help?', 'Everyone nearby can read it.', 'Call')) await _call();
              },
        child: ExcludeSemantics(
          child: Listener(
            onPointerDown: (_) => _busy ? null : _hold.forward(),
            onPointerUp: (_) => _let(),
            onPointerCancel: (_) => _let(),
            child: AnimatedBuilder(
              animation: _hold,
              builder: (_, child) => Stack(
                alignment: Alignment.center,
                children: [
                  SizedBox.square(
                    dimension: 226,
                    child: CircularProgressIndicator(
                      value: _hold.value,
                      strokeWidth: 9,
                      color: Colors.white,
                      backgroundColor: const Color(0x33FFFFFF),
                    ),
                  ),
                  Morph(Petal(8, .1 * (1 - _hold.value)), color: ink, size: 196, child: child),
                ],
              ),
              child: const Text(
                'Hold for\n3 seconds',
                textAlign: TextAlign.center,
                textScaler: TextScaler.noScaling,
                style: TextStyle(color: Colors.white, fontSize: 27, height: 1.1, fontWeight: FontWeight.w800),
              ),
            ),
          ),
        ),
      ),
    ),
    Text(
      s.stage == Stage.ready
          ? 'This is not private. Anyone nearby can read it, and it shows your name.'
          : 'This is not private. Anyone nearby can read it. Your name is left out while the app is locked.',
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 16, height: 1.35, color: ink),
    ),
  ];

  List<Widget> _going(MeshHelp mine) => [
    Column(
      children: [
        const SizedBox(height: 20),
        const Morph(
          Petal(8, .1),
          color: ink,
          size: 170,
          spins: 6,
          child: Icon(Icons.campaign, color: Colors.white, size: 80),
        ),
        const SizedBox(height: 26),
        const Text(
          'Calling for help',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 34, height: 1.1, fontWeight: FontWeight.w800, color: ink),
        ),
        const SizedBox(height: 12),
        Text(
          switch (s.status?.links ?? 0) {
            0 => 'No phone with $appName is in range yet. Your call goes out to each one that comes near. Keep the app open.',
            1 => 'Sent to 1 phone in range, which passes it on.',
            final n => 'Sent to $n phones in range, which pass it on.',
          },
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 18, height: 1.35, color: ink),
        ),
        const SizedBox(height: 20),
        if (mine.coming.isNotEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(26)),
            child: Text(
              'On their way: ${mine.coming.map((n) => n.isEmpty ? 'someone' : n).join(', ')}',
              style: const TextStyle(fontSize: 19, height: 1.3, fontWeight: FontWeight.w700, color: ink),
            ),
          ),
      ],
    ),
    Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Column(
        spacing: 12,
        children: [
          const Text('It stops by itself after 30 minutes.', style: TextStyle(fontSize: 16, color: ink)),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(backgroundColor: ink, foregroundColor: Colors.white),
              onPressed: _busy ? null : () => _run(s.endHelp),
              child: const Text('I’m OK now'),
            ),
          ),
        ],
      ),
    ),
  ];
}

/// Covers everything when someone nearby calls for help.
class HelpComing extends StatelessWidget {
  const HelpComing(this.store, this.call, {super.key});
  final ChatStore store;
  final MeshHelp call;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final who = call.name.isEmpty ? 'Someone' : call.name;
    final what = call.reason < _reasons.length ? _reasons[call.reason].$2 : 'needs help';
    final age = DateTime.now().difference(call.at).inMinutes;
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(28, 12, 28, 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight - 28),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(
                    child: PopIn(
                      scale: .3,
                      curve: bouncy,
                      child: Morph(
                        Petal(8, .1),
                        color: alarm,
                        size: 170,
                        child: Icon(Icons.campaign, color: ink, size: 84),
                      ),
                    ),
                  ),
                  const SizedBox(height: 26),
                  Text(
                    'Someone nearby $what',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 31, height: 1.12, fontWeight: FontWeight.w800),
                  ),
                  if (call.place.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      '“${call.place}”',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 21, height: 1.3, fontWeight: FontWeight.w600),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Text(
                    '$who called ${age < 1 ? 'just now' : '$age min ago'}, over Bluetooth. Other phones may have passed it on, so they could be some way off.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: l.faint, fontSize: 17, height: 1.38),
                  ),
                  const SizedBox(height: 20),
                  const Notice(
                    'Anyone can send this under any name, so it could be a false call or a trap. Call your emergency number, and don’t go alone.',
                  ),
                  const SizedBox(height: 22),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: alarm, foregroundColor: ink),
                    onPressed: () => store.answerHelp(call, true),
                    child: const Text('I’m going to help'),
                  ),
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: () => store.answerHelp(call, false),
                    child: Text('Close', style: TextStyle(color: l.text, fontSize: 17)),
                  ),
                  Text(
                    'They see ${store.stage == Stage.ready ? 'your name' : 'that someone is coming'} only if you say you are going.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: l.faint, fontSize: 15),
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
