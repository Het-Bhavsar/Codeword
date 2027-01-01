import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'look.dart';
import 'motion.dart';
import 'store.dart';

class LoadingPage extends StatelessWidget {
  const LoadingPage(this.store, {super.key});
  final ChatStore store;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: store.problem == null
          ? const Cluster(size: 150)
          : Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_explain(store.problem!), textAlign: TextAlign.center),
                  const SizedBox(height: 20),
                  FilledButton(onPressed: () => store.start(''), child: const Text('Try again')),
                ],
              ),
            ),
    ),
  );
}

String _explain(String code) => switch (code) {
  'NoPermission' => 'Bluetooth is not allowed. Turn it on for $appName in your phone’s settings.',
  'Damaged' => 'The saved data could not be read.',
  _ => 'Could not start ($code).',
};

class WelcomePage extends StatefulWidget {
  const WelcomePage(this.store, {super.key});
  final ChatStore store;

  @override
  State<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends State<WelcomePage> {
  final _name = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final name = _name.text.trim();
    if (name.isEmpty || _busy) return;
    setState(() => _busy = true);
    await widget.store.start(name);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final problem = widget.store.problem;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Center(child: Cluster(size: 210)),
                const SizedBox(height: 28),
                Text(
                  'Private chats, with or without internet',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 32, height: 1.12, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 12),
                Text(
                  'No phone number, no account, no AI. Only you and the people you write to can read your chats.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Look.of(context).faint, fontSize: 17.5, height: 1.4),
                ),
                const SizedBox(height: 32),
                TextField(
                  controller: _name,
                  maxLength: 40,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(hintText: 'Your name', counterText: ''),
                  onSubmitted: (_) => _start(),
                ),
                const SizedBox(height: 12),
                FilledButton(onPressed: _busy ? null : _start, child: const Text('Start')),
                const SizedBox(height: 12),
                Text(
                  problem == null
                      ? 'Your phone will ask to use Bluetooth. That is how messages travel without internet.'
                      : _explain(problem),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: problem == null ? Look.of(context).faint : Look.of(context).warn, fontSize: 15, height: 1.35),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class LockPage extends StatefulWidget {
  const LockPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<LockPage> createState() => _LockPageState();
}

class _LockPageState extends State<LockPage> {
  String? _error;
  bool _busy = false;

  Future<void> _try(String pin) async {
    setState(() => _busy = true);
    final e = await widget.store.unlock(pin);
    if (mounted) {
      setState(() {
        _busy = false;
        _error = e;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: PinPad(title: 'Enter your PIN', note: _error, isError: _error != null, isBusy: _busy, onDone: _try),
    ),
  );
}

/// Takes 4 to 12 digits.
class PinPad extends StatefulWidget {
  const PinPad({
    super.key,
    required this.title,
    required this.onDone,
    this.note,
    this.isError = false,
    this.isBusy = false,
  });

  final String title;
  final String? note;
  final bool isError;
  final bool isBusy;
  final void Function(String pin) onDone;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  String _pin = '';
  int _shakes = 0;

  @override
  void didUpdateWidget(PinPad old) {
    super.didUpdateWidget(old);
    if (widget.isError && (old.isBusy || !old.isError) && !widget.isBusy) _shakes++;
  }

  void _digit(int d) {
    HapticFeedback.selectionClick();
    if (_pin.length < 12) setState(() => _pin += '$d');
  }

  void _done() {
    final pin = _pin;
    setState(() => _pin = '');
    widget.onDone(pin);
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final hue = hues[_pin.length % hues.length];
    Widget key(Widget child, VoidCallback? onTap, {String? label, bool strong = false}) => Press(
      label: label,
      onTap: widget.isBusy ? null : onTap,
      child: Morph(
        strong && onTap != null ? const Petal(6, .1) : unchecked,
        color: strong && onTap != null ? hue : l.raised,
        size: 78,
        child: child,
      ),
    );
    Widget digit(int d) => key(Text('$d', style: const TextStyle(fontSize: 31, height: 1.1, fontWeight: FontWeight.w600)), () => _digit(d));
    Widget row(List<Widget> keys) => Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, spacing: 24, children: keys),
    );
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Text(widget.title, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800)),
            const SizedBox(height: 22),
            SizedBox(
              height: 30,
              child: widget.isBusy
                  ? const SizedBox.square(dimension: 26, child: CircularProgressIndicator(strokeWidth: 3))
                  : Shake(
                      count: _shakes,
                      child: FittedBox(
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: 8,
                          children: [
                            for (var i = 0; i < (_pin.length < 4 ? 4 : _pin.length); i++)
                              Morph(
                                i < _pin.length ? checkedShape(i) : unchecked,
                                color: i < _pin.length ? hues[i % hues.length] : l.line,
                                size: 28,
                                spins: .5,
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 14),
            Text(
              widget.note ?? '',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 16, color: widget.isError ? l.warn : l.faint),
            ),
            for (final r in [
              [1, 2, 3],
              [4, 5, 6],
              [7, 8, 9],
            ])
              row([for (final d in r) digit(d)]),
            row([
              key(
                const Icon(Icons.backspace_outlined),
                _pin.isEmpty ? null : () => setState(() => _pin = _pin.substring(0, _pin.length - 1)),
                label: 'Delete a digit',
              ),
              digit(0),
              key(
                Icon(Icons.arrow_forward, size: 30, color: _pin.length < 4 ? l.faint : ink),
                _pin.length < 4 ? null : _done,
                label: 'Done',
                strong: true,
              ),
            ]),
          ],
        ),
      ),
    );
  }
}
