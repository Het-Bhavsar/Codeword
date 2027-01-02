import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'devices.dart';
import 'help.dart';
import 'look.dart';
import 'motion.dart';
import 'move.dart';
import 'route.dart';
import 'server.dart';
import 'setup.dart';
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
                  Text(explain(store.problem!), textAlign: TextAlign.center),
                  const SizedBox(height: 20),
                  FilledButton(onPressed: () => store.start(''), child: const Text('Try again')),
                ],
              ),
            ),
    ),
  );
}

String explain(String code) => switch (code) {
  'NoPermission' => 'Bluetooth is not allowed. Turn it on for $appName in your phone’s settings.',
  'Unlinked' => 'This device was taken off the account, and everything on it is erased.',
  'Moved' => 'Everything is on your new phone now, and erased here.',
  'Damaged' => 'The saved data could not be read.',
  _ => 'Could not start ($code).',
};

/// The icon and the name. The icon brings its own dark ground, so it fits both looks.
class Brand extends StatelessWidget {
  const Brand({super.key});

  @override
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 12,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(11),
          child: Image.asset('assets/icon.png', width: 40, height: 40, excludeFromSemantics: true),
        ),
        const Text(appName, style: TextStyle(fontSize: 25, fontWeight: FontWeight.w800)),
      ],
    ),
  );
}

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

  Future<void> _server() async {
    final s = widget.store;
    if (s.firstServer != null) return s.setFirstServer(null);
    final url = await Navigator.of(context).push<String>(GrowRoute(color: Look.of(context).raised, builder: (_) => JoinServer(s)));
    if (url != null) s.setFirstServer(url);
  }

  @override
  Widget build(BuildContext context) {
    final problem = widget.store.problem;
    final server = widget.store.firstServer;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(28, 12, 28, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Brand(),
                const RouteStory(),
                const SizedBox(height: 18),
                Text(
                  'Private chats, with or without internet',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 29, height: 1.12, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 12),
                Text(
                  'No phone number, no email, no AI.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Look.of(context).faint, fontSize: 17.5, height: 1.4),
                ),
                const SizedBox(height: 14),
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
                      : explain(problem),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: problem == null ? Look.of(context).faint : Look.of(context).warn, fontSize: 15, height: 1.35),
                ),
                const SizedBox(height: 14),
                TextButton(
                  onPressed: _busy ? null : () => startMove(context, widget.store),
                  child: Text(
                    'Move from my old phone',
                    style: TextStyle(color: Look.of(context).text, fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                ),
                TextButton(
                  onPressed: _busy ? null : () => nameDevice(context, widget.store),
                  child: Text(
                    'Link to my phone',
                    style: TextStyle(color: Look.of(context).text, fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                ),
                Builder(
                  builder: (here) => TextButton(
                    onPressed: () => Navigator.of(context).push(
                      GrowRoute<void>(
                        from: placeOf(here),
                        color: sun,
                        builder: (_) => Theme(data: sunTheme(), child: RecoverPage(widget.store)),
                      ),
                    ),
                    child: Text(
                      widget.store.foundBackup ? 'Your old account was found. Bring it back' : 'I have a recovery key',
                      style: TextStyle(color: Look.of(context).text, fontSize: 17, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _busy ? null : _server,
                  child: Text(
                    server == null ? 'Use a private server' : 'Using ${hostOf(server)}. Undo',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Look.of(context).text, fontSize: 17, fontWeight: FontWeight.w700),
                  ),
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
  Timer? _clock;
  DateTime? _until;
  late final AppLifecycleListener _life;

  ChatStore get s => widget.store;

  @override
  void initState() {
    super.initState();
    _wait();
    final now = WidgetsBinding.instance.lifecycleState;
    // It may have locked in a pocket, where there is no one to ask.
    var asked = now == null || now == AppLifecycleState.resumed;
    _life = AppLifecycleListener(
      onResume: () {
        if (!asked) _face();
        asked = true;
      },
    );
    if (asked) WidgetsBinding.instance.addPostFrameCallback((_) => _face());
  }

  @override
  void dispose() {
    _clock?.cancel();
    _life.dispose();
    super.dispose();
  }

  void _wait() {
    final wait = s.status?.wait ?? Duration.zero;
    _clock?.cancel();
    _until = null;
    if (wait == Duration.zero) return;
    _until = DateTime.now().add(wait);
    _clock = Timer.periodic(const Duration(seconds: 1), (t) {
      setState(() {
        if (DateTime.now().isBefore(_until!)) return;
        t.cancel();
        _until = null;
        _error = null;
      });
    });
  }

  Future<void> _face() async {
    if (!(s.biometrics?.isOn ?? false) || _busy || !mounted) return;
    await _run(s.unlockWithFace);
  }

  Future<void> _run(Future<String?> Function() job) async {
    setState(() => _busy = true);
    final e = await job();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = e == '' ? null : e;
      _wait();
    });
  }

  @override
  Widget build(BuildContext context) {
    final left = _until?.difference(DateTime.now());
    final face = s.biometrics;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: PinPad(
                title: 'Enter your PIN',
                note: left == null ? _error : 'Too many tries. Next one in ${_short(left)}.',
                isError: _error != null || left != null,
                isBusy: _busy,
                isOff: left != null,
                onDone: (pin) => _run(() => s.unlock(pin)),
                extra: face != null && face.isOn ? (faceIcon(face), 'Use ${face.name}', _face) : null,
              ),
            ),
            TextButton.icon(
              onPressed: () => openHelp(context, s),
              icon: Icon(Icons.campaign_outlined, color: Look.of(context).faint),
              label: Text('Call for help', style: TextStyle(color: Look.of(context).faint, fontSize: 16)),
            ),
          ],
        ),
      ),
    );
  }
}

String _short(Duration d) {
  final s = d.inSeconds + 1;
  return s < 60
      ? '$s seconds'
      : s < 3600
      ? '${(s / 60).ceil()} minutes'
      : '${(s / 3600).ceil()} hours';
}

const pinDigits = 6;

/// Takes 6 digits, and is done at the last one.
class PinPad extends StatefulWidget {
  const PinPad({
    super.key,
    required this.title,
    required this.onDone,
    this.note,
    this.isError = false,
    this.isBusy = false,
    this.isOff = false,
    this.extra,
  });

  final String title;
  final String? note;
  final bool isError;
  final bool isBusy;
  final bool isOff;
  final void Function(String pin) onDone;

  /// One more key: its icon, what it is for, and what it does.
  final (IconData, String, VoidCallback)? extra;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  String _pin = '';
  int _shakes = 0;

  bool get _ready => !widget.isBusy && !widget.isOff;

  @override
  void didUpdateWidget(PinPad old) {
    super.didUpdateWidget(old);
    if (widget.isError && (old.isBusy || !old.isError) && !widget.isBusy) _shakes++;
  }

  Future<void> _digit(int d) async {
    if (_pin.length >= pinDigits) return;
    HapticFeedback.selectionClick();
    setState(() => _pin += '$d');
    if (_pin.length < pinDigits) return;
    // Lets the last shape land.
    await Future<void>.delayed(ms(context, 220));
    if (!mounted) return;
    final pin = _pin;
    setState(() => _pin = '');
    widget.onDone(pin);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) => _pad(context, box.maxHeight));
  }

  Widget _pad(BuildContext context, double tall) {
    final l = Look.of(context);
    // Short screens get smaller keys, so that the last row is not cut off.
    final words = MediaQuery.textScalerOf(context).scale(35) + 66 + (widget.note == '' ? 0 : MediaQuery.textScalerOf(context).scale(42));
    final gap = tall < 600 ? 10.0 : 16.0;
    final side = ((tall - 48 - words) / 4 - gap).clamp(54.0, 78.0);
    Widget key(Widget child, VoidCallback? onTap, {String? label, Petal shape = unchecked, Color? color}) => Press(
      label: label,
      onTap: _ready ? onTap : null,
      child: Opacity(
        opacity: widget.isOff ? .4 : 1,
        child: Morph(shape, color: color ?? l.raised, size: side, child: child),
      ),
    );
    Widget digit(int d) => key(Text('$d', style: const TextStyle(fontSize: 31, height: 1.1, fontWeight: FontWeight.w600)), () => _digit(d));
    Widget row(List<Widget> keys) => Padding(
      padding: EdgeInsets.only(top: gap),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(mainAxisAlignment: MainAxisAlignment.center, spacing: 24, children: keys),
      ),
    );
    final extra = widget.extra;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Text(
              widget.title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 30, height: 1.15, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 22),
            Semantics(
              label: '${_pin.length} of $pinDigits digits',
              child: SizedBox(
                height: 30,
                child: widget.isBusy
                    ? const SizedBox.square(dimension: 26, child: CircularProgressIndicator(strokeWidth: 3))
                    : Shake(
                        count: _shakes,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          spacing: 9,
                          children: [
                            for (var i = 0; i < pinDigits; i++)
                              Morph(
                                i < _pin.length ? checkedShape(i) : unchecked,
                                color: i < _pin.length ? hues[i % hues.length] : l.line,
                                size: 29,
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
              style: TextStyle(fontSize: 16, height: 1.3, color: widget.isError ? l.warn : l.faint),
            ),
            for (final r in [
              [1, 2, 3],
              [4, 5, 6],
              [7, 8, 9],
            ])
              row([for (final d in r) digit(d)]),
            row([
              if (extra == null)
                SizedBox(width: side)
              else
                key(
                  Icon(extra.$1, size: 34, color: ink),
                  extra.$3,
                  label: extra.$2,
                  shape: const Petal(6, .1),
                  color: hues[2],
                ),
              digit(0),
              key(
                const Icon(Icons.backspace_outlined),
                _pin.isEmpty ? null : () => setState(() => _pin = _pin.substring(0, _pin.length - 1)),
                label: 'Delete a digit',
              ),
            ]),
          ],
        ),
      ),
    );
  }
}

/// Asks for a new PIN twice.
class NewPin extends StatefulWidget {
  const NewPin({super.key, required this.onDone, this.isDecoy = false, this.note = ''});
  final bool isDecoy;
  final String note;
  final void Function(String pin) onDone;

  @override
  State<NewPin> createState() => _NewPinState();
}

class _NewPinState extends State<NewPin> {
  String? _first;
  String? _error;

  void _done(String pin) {
    if (_first == pin) return widget.onDone(pin);
    setState(() {
      _error = _first != null
          ? 'They did not match. Start again.'
          : isEasy(pin)
          ? 'That one is easy to guess. Pick another.'
          : null;
      _first = _error == null ? pin : null;
    });
  }

  @override
  Widget build(BuildContext context) => PinPad(
    title: _first != null
        ? 'Type it again'
        : widget.isDecoy
        ? 'New decoy PIN'
        : 'Pick a 6-digit PIN',
    note: _error ?? (_first == null ? widget.note : ''),
    isError: _error != null,
    onDone: _done,
  );
}

/// What people try first: one digit six times, or six in a row.
bool isEasy(String pin) {
  final d = pin.codeUnits;
  return const [0, 1, -1].any((step) => [for (var i = 1; i < d.length; i++) d[i] - d[i - 1]].every((x) => x == step)) ||
      RegExp(r'^(\d{2})\1\1$|^(\d{3})\2$').hasMatch(pin);
}
