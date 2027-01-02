import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'look.dart';
import 'motion.dart';
import 'profile.dart';
import 'start.dart';
import 'store.dart';

IconData faceIcon(MeshBiometrics b) => b.name == 'Face ID' ? Icons.face : Icons.fingerprint;

String get _cloud => defaultTargetPlatform == TargetPlatform.iOS ? 'iCloud' : 'Google';

/// What comes after the name, once: a picture and bio, a PIN, a face or finger, a recovery key.
class SetupPage extends StatefulWidget {
  const SetupPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<SetupPage> createState() => _SetupPageState();
}

enum _Step { profile, pin, face, key }

class _SetupPageState extends State<SetupPage> {
  // A linked device gets the profile from the main phone, which also has the recovery key.
  late _Step _step = s.isLinked ? _Step.pin : _Step.profile;
  String _pin = '';

  ChatStore get s => widget.store;

  void _go(_Step next) => next == _Step.key && s.isLinked ? s.finishSetup() : setState(() => _step = next);

  Future<void> _setPin(String pin) async {
    try {
      await s.setPin(pin);
    } on MeshException catch (e) {
      if (mounted) toast(context, 'The PIN could not be set (${e.code}).');
      return;
    }
    _pin = pin;
    if (mounted) _go(s.biometrics == null ? _Step.key : _Step.face);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 14, 10, 0),
            child: SizedBox(
              height: 48,
              child: Row(
                spacing: 8,
                children: [
                  for (final (i, step) in _Step.values.indexed.where((x) => !s.isLinked || x.$2 == _Step.pin || x.$2 == _Step.face))
                    Morph(
                      step.index <= _step.index ? checkedShape(i) : unchecked,
                      color: step.index <= _step.index ? hues[i] : Look.of(context).line,
                      size: step == _step ? 28 : 18,
                      spins: 1,
                    ),
                  const Spacer(),
                  if (_step == _Step.profile || _step == _Step.pin)
                    TextButton(onPressed: () => _go(_step == _Step.profile ? _Step.pin : _Step.key), child: _quiet(context, 'Not now')),
                ],
              ),
            ),
          ),
          Expanded(
            child: PopIn(
              key: ValueKey(_step),
              from: const Offset(0, 60),
              scale: .9,
              child: switch (_step) {
                _Step.profile => ProfileEditor(s, title: 'Show your friends who you are', onDone: () => _go(_Step.pin)),
                _Step.pin => NewPin(note: 'It opens the app, and locks your chats if someone takes your phone.', onDone: _setPin),
                _Step.face => _FaceStep(s, () => _pin, () => _go(_Step.key)),
                _Step.key => RecoveryKey(s, isUsedUp: s.isRecovered, onDone: s.finishSetup, onLater: s.finishSetup),
              },
            ),
          ),
        ],
      ),
    ),
  );
}

Widget _quiet(BuildContext context, String text) => Text(
  text,
  style: TextStyle(color: Look.of(context).text, fontSize: 17, fontWeight: FontWeight.w600),
);

/// A picture, a title, some text, and buttons at the bottom.
class Say extends StatelessWidget {
  const Say({super.key, required this.picture, required this.title, required this.text, required this.buttons});
  final Widget picture;
  final String title, text;
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(28, 0, 28, 18),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: Center(
            child: SingleChildScrollView(
              child: Column(
                children: [
                  picture,
                  const SizedBox(height: 28),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 32, height: 1.12, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    text,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Look.of(context).faint, fontSize: 17.5, height: 1.4),
                  ),
                  const SizedBox(height: 20),
                ],
              ),
            ),
          ),
        ),
        ...buttons,
      ],
    ),
  );
}

class _FaceStep extends StatelessWidget {
  const _FaceStep(this.store, this.pin, this.onDone);
  final ChatStore store;
  final String Function() pin;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final b = store.biometrics!;
    final what = b.name.contains('Face ID')
        ? 'your face'
        : b.name == 'Touch ID'
        ? 'your finger'
        : 'your face or finger';
    return Say(
      picture: Morph(
        const Petal(6, .1),
        color: hues[2],
        size: 170,
        child: Icon(faceIcon(b), size: 84, color: ink),
      ),
      title: b.name.startsWith('Face or') ? 'Open with a face or finger?' : 'Open with ${b.name}?',
      text:
          'It is quicker than the PIN, and your PIN still works. But someone can hold the phone to $what against your will. '
          'If that worries you, use only the PIN.',
      buttons: [
        FilledButton(
          onPressed: () async {
            if (await store.turnOnFace(pin())) onDone();
          },
          child: Text(b.name.startsWith('Face or') ? 'Turn it on' : 'Turn on ${b.name}'),
        ),
        const SizedBox(height: 6),
        TextButton(onPressed: onDone, child: _quiet(context, 'Only my PIN')),
      ],
    );
  }
}

/// Shows 24 words, checks that they were written down, and saves the file.
class RecoveryKey extends StatefulWidget {
  const RecoveryKey(this.store, {super.key, required this.onDone, this.onLater, this.isUsedUp = false});
  final ChatStore store;
  final bool isUsedUp;
  final VoidCallback onDone;
  final VoidCallback? onLater;

  @override
  State<RecoveryKey> createState() => _RecoveryKeyState();
}

enum _Part { why, words, check, file }

class _RecoveryKeyState extends State<RecoveryKey> {
  _Part _part = _Part.why;
  List<String> _words = [];

  /// The places asked for, with the words to choose from.
  List<(int, List<String>)> _asks = [];
  int _wrong = 0;

  Future<void> _make() async {
    final w = (await widget.store.mesh.newRecovery()).split(' ');
    if (mounted) {
      setState(() {
        _words = w;
        _part = _Part.words;
      });
    }
  }

  void _ask() {
    final r = Random.secure();
    final places = [for (var i = 0; i < _words.length; i++) i]..shuffle(r);
    _asks = [
      for (final p in places.take(3).toList()..sort())
        (
          p,
          <String>[
            _words[p],
            ...({..._words}..remove(_words[p])).toList()..shuffle(r),
          ].take(4).toList()..shuffle(r),
        ),
    ];
    setState(() => _part = _Part.check);
  }

  Future<void> _pick(String word) async {
    if (word != _words[_asks.first.$1]) return setState(() => _wrong++);
    HapticFeedback.selectionClick();
    if (_asks.length > 1) return setState(() => _asks = _asks.sublist(1));
    await widget.store.keepRecovery(_words.join(' '));
    // Out of memory as soon as they are not needed.
    if (mounted) {
      setState(() {
        _words = const [];
        _asks = const [];
        _part = _Part.file;
      });
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: ms(context, 260),
    child: KeyedSubtree(key: ValueKey(_part), child: _body(context)),
  );

  Widget _body(BuildContext context) {
    final l = Look.of(context);
    switch (_part) {
      case _Part.why:
        return Say(
          picture: Morph(
            const Petal(8, .07),
            color: hues[1],
            size: 170,
            child: const Icon(Icons.key, size: 84, color: ink),
          ),
          title: widget.isUsedUp ? 'Make a new recovery key' : 'If you lose this phone',
          text: widget.isUsedUp
              ? 'The key you just used is spent. Make a new one now, or losing this phone means losing your account.'
              : '24 words bring your account, contacts and groups to a new phone. Your chats don’t come back. '
                    'We have no copy, so we can’t reset it for you.',
          buttons: [
            FilledButton(onPressed: _make, child: const Text('Show my 24 words')),
            if (widget.onLater != null) ...[
              const SizedBox(height: 6),
              TextButton(onPressed: widget.onLater, child: _quiet(context, 'Later')),
            ],
          ],
        );
      case _Part.words:
        return Padding(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  children: [
                    const Text(
                      'Write these on paper',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 29, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'In this order, and not as a screenshot. Anyone with them and your backup file can take your account.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: l.faint, fontSize: 16, height: 1.3),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 10,
                      children: [
                        for (final from in [0, 12])
                          Expanded(
                            child: Column(
                              children: [
                                for (var i = from; i < from + 12 && i < _words.length; i++)
                                  PopIn(
                                    delay: 22 * i,
                                    from: const Offset(0, 14),
                                    scale: .7,
                                    child: Container(
                                      margin: const EdgeInsets.only(bottom: 5),
                                      padding: const EdgeInsets.fromLTRB(6, 3, 10, 3),
                                      decoration: BoxDecoration(color: l.raised, borderRadius: BorderRadius.circular(20)),
                                      child: Row(
                                        spacing: 9,
                                        children: [
                                          Morph(
                                            checkedShape(i),
                                            color: hues[i % hues.length],
                                            size: 28,
                                            child: Text(
                                              '${i + 1}',
                                              textScaler: TextScaler.noScaling,
                                              style: const TextStyle(color: ink, fontSize: 13.5, height: 1.1, fontWeight: FontWeight.w700),
                                            ),
                                          ),
                                          Flexible(
                                            child: Text(
                                              _words[i],
                                              style: const TextStyle(fontSize: 17.5, height: 1.2, fontWeight: FontWeight.w600),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              FilledButton(onPressed: _ask, child: const Text('I wrote them down')),
            ],
          ),
        );
      case _Part.check:
        final (place, options) = _asks.first;
        return Padding(
          padding: const EdgeInsets.fromLTRB(28, 0, 28, 18),
          child: Column(
            children: [
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    child: Shake(
                      count: _wrong,
                      child: Column(
                        children: [
                          Morph(
                            checkedShape(place),
                            color: hues[place % hues.length],
                            size: 130,
                            spins: 1,
                            child: Text(
                              '${place + 1}',
                              textScaler: TextScaler.noScaling,
                              style: const TextStyle(color: ink, fontSize: 54, height: 1.1, fontWeight: FontWeight.w800),
                            ),
                          ),
                          const SizedBox(height: 24),
                          Text(
                            'Which word is number ${place + 1}?',
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 28, height: 1.15, fontWeight: FontWeight.w800),
                          ),
                          const SizedBox(height: 22),
                          for (final (i, w) in options.indexed)
                            PopIn(
                              key: ValueKey((place, w)),
                              delay: 50 * i,
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: Press(
                                  onTap: () => _pick(w),
                                  child: Container(
                                    constraints: const BoxConstraints(minHeight: 58),
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(color: l.raised, borderRadius: BorderRadius.circular(29)),
                                    child: Text(w, style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700)),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              TextButton(onPressed: () => setState(() => _part = _Part.words), child: _quiet(context, 'Show the words again')),
            ],
          ),
        );
      case _Part.file:
        return Say(
          picture: Morph(
            const Petal(5, .12),
            color: hues[0],
            size: 170,
            child: const Icon(Icons.inventory_2_outlined, size: 76, color: ink),
          ),
          title: 'Keep the file too',
          text:
              'The words open a small sealed file with your account. It goes into this phone’s own $_cloud backup, if you have that on. '
              'Save a copy somewhere else as well: without the file, the words can’t help.',
          buttons: [
            FilledButton(onPressed: () => saveCopy(context, widget.store), child: const Text('Save a copy')),
            const SizedBox(height: 6),
            TextButton(onPressed: widget.onDone, child: _quiet(context, 'Done')),
          ],
        );
    }
  }
}

Future<void> saveCopy(BuildContext context, ChatStore store) async {
  String? text;
  try {
    if (await store.exportBackup()) text = 'Saved. Save it again when you add new people.';
  } on MeshException {
    text = 'The file could not be saved there.';
  }
  if (text != null && context.mounted) toast(context, text);
}

/// Brings an old account to this phone.
class RecoverPage extends StatefulWidget {
  const RecoverPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<RecoverPage> createState() => _RecoverPageState();
}

class _RecoverPageState extends State<RecoverPage> {
  final _words = TextEditingController();
  Uint8List? _file;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _words.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    try {
      final f = await widget.store.pickBackup();
      if (f != null && mounted) {
        setState(() {
          _file = f;
          _error = null;
        });
      }
    } on MeshException {
      if (mounted) setState(() => _error = 'That file could not be read.');
    }
  }

  Future<void> _go() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.store.recover(_words.text, _file);
    } on MeshException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = switch (e.code) {
          'WrongWords' => 'These words don’t open this file. Check each word and the order.',
          'NoBackup' => 'Choose your backup file first.',
          _ => explain(e.code),
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final found = _file != null || widget.store.foundBackup;
    return Scaffold(
      appBar: AppBar(title: const Text('Restore account')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          children: [
            const Text('1. Your backup file', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            Press(
              onTap: _pick,
              label: 'Choose a file',
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: l.raised, borderRadius: BorderRadius.circular(26)),
                child: Row(
                  spacing: 14,
                  children: [
                    Morph(
                      found ? const Petal(6, .1) : unchecked,
                      color: found ? hues[2] : l.line,
                      size: 48,
                      spins: 1,
                      child: Icon(found ? Icons.check : Icons.folder_open, color: ink),
                    ),
                    Expanded(
                      child: Text(
                        _file != null
                            ? 'File chosen. Tap to change it.'
                            : found
                            ? 'Found on this phone. Tap to use another.'
                            : 'Choose account.meshbackup',
                        style: const TextStyle(fontSize: 17, height: 1.3, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 26),
            const Text('2. Your 24 words', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700)),
            const SizedBox(height: 10),
            TextField(
              controller: _words,
              minLines: 4,
              maxLines: 8,
              autocorrect: false,
              enableSuggestions: false,
              // Keyboards must not learn these.
              enableIMEPersonalizedLearning: false,
              textCapitalization: TextCapitalization.none,
              style: const TextStyle(fontSize: 18, height: 1.4),
              decoration: const InputDecoration(hintText: 'In order, with spaces between'),
            ),
            const SizedBox(height: 18),
            ListenableBuilder(
              listenable: _words,
              builder: (_, _) => FilledButton(
                onPressed: _busy || !found || _words.text.trim().isEmpty ? null : _go,
                child: Text(_busy ? 'Opening…' : 'Bring it back'),
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: l.warn, fontSize: 16, height: 1.35, fontWeight: FontWeight.w600),
                ),
              ),
            const SizedBox(height: 20),
            Text(
              'Your contacts and groups come back, your chats don’t. Each contact hears that you moved, and your old phone '
              'stops getting their messages.',
              style: TextStyle(color: l.text, fontSize: 16, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }
}
