import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'code.dart';
import 'look.dart';
import 'motion.dart';
import 'people.dart';
import 'settings.dart';
import 'store.dart';

/// Before a new device starts: what the others will call it.
Future<void> nameDevice(BuildContext context, ChatStore s) async {
  final wide = MediaQuery.sizeOf(context).shortestSide >= 600;
  final name = await showDialog<String>(context: context, builder: (_) => _NameDialog(wide ? 'Tablet' : 'Second phone'));
  if (name != null && name.isNotEmpty) await s.startLinking(name);
}

class _NameDialog extends StatefulWidget {
  const _NameDialog(this.first);
  final String first;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.first);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Name this device'),
    content: TextField(
      controller: _name,
      maxLength: 30,
      decoration: const InputDecoration(counterText: '', helperText: 'You see this name in your list of devices', helperMaxLines: 2),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      TextButton(onPressed: () => Navigator.pop(context, _name.text.trim()), child: const Text('Next')),
    ],
  );
}

/// On the new device: shows a code, scans the answer, and waits for the phone.
class NewDevicePage extends StatefulWidget {
  const NewDevicePage(this.store, {super.key});
  final ChatStore store;

  @override
  State<NewDevicePage> createState() => _NewDevicePageState();
}

class _NewDevicePageState extends State<NewDevicePage> {
  String? _code, _error;
  bool _scans = false, _working = false;
  var _catcher = CodeCatcher();

  ChatStore get s => widget.store;

  @override
  void initState() {
    super.initState();
    if (s.devices.isNotEmpty) return;
    s.mesh.invite().then(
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
      await s.finishLink(code);
      HapticFeedback.heavyImpact();
      if (mounted) setState(() => _error = null);
    } on MeshException {
      if (mounted) setState(() => _error = 'That is not the answer to this device’s code. Start again on your phone.');
    } finally {
      _working = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final waits = s.devices.isNotEmpty;
    return CodeStage(
      code: _code,
      isScanning: _scans,
      onSeen: _seen,
      onRefused: () => setState(() {
        _scans = false;
        _error = noCamera;
      }),
      middle: waits ? const Cluster(size: 230) : null,
      title: waits
          ? 'Joining your phone'
          : _scans
          ? 'Point at your phone'
          : 'Scan this with your phone',
      note: waits
          ? 'Keep $appName open on both. This takes up to a minute.'
          : _scans
          ? _catcher.note
          : 'On your phone: Settings, Your devices, Link a device. Then scan what it shows.',
      error: _error,
      icon: waits
          ? Icons.close
          : _scans
          ? Icons.qr_code
          : Icons.qr_code_scanner,
      button: waits
          ? 'Cancel'
          : _scans
          ? 'Show this device’s code'
          : 'Scan my phone',
      onButton: waits
          ? s.wipe
          : () => setState(() {
              _scans = !_scans;
              _error = null;
            }),
      onBack: waits ? null : s.wipe,
    );
  }
}

/// On the main phone: scans the new device's code and shows the answer.
class LinkPage extends StatefulWidget {
  const LinkPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<LinkPage> createState() => _LinkPageState();
}

class _LinkPageState extends State<LinkPage> {
  String? _answer, _error;
  bool _working = false;
  var _catcher = CodeCatcher();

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
      final answer = await widget.store.linkDevice(code);
      HapticFeedback.heavyImpact();
      if (mounted) setState(() => _answer = answer);
    } on MeshException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.code == 'TooMany'
              ? 'You have four other devices already. Remove one first.'
              : 'That code did not work. Start again there.',
        );
      }
    } finally {
      _working = false;
    }
  }

  @override
  Widget build(BuildContext context) => CodeStage(
    code: _answer,
    isScanning: _answer == null,
    onSeen: _seen,
    onRefused: () => setState(() => _error = noCamera),
    title: _answer == null ? 'Point at the new device' : 'Now scan this with the new device',
    note: _answer == null ? _catcher.note : 'Keep this open until it says it is joining.',
    error: _error,
    icon: _answer == null ? Icons.close : Icons.check,
    button: _answer == null ? 'Cancel' : 'It worked there',
    onButton: () => Navigator.pop(context),
  );
}

class DevicesPage extends StatelessWidget {
  const DevicesPage(this.store, {super.key});
  final ChatStore store;

  Future<void> _add(BuildContext context) async {
    final nav = Navigator.of(context);
    if ((store.status?.hasPin ?? false) && await askPin(context, store) == null) return;
    if (!nav.mounted) return;
    await nav.push(GrowRoute<void>(color: const Color(0xFF0B110E), builder: (_) => LinkPage(store)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Your devices')),
    body: SafeArea(
      top: false,
      bottom: false,
      child: ListenableBuilder(listenable: store, builder: (context, _) => _list(context)),
    ),
  );

  Widget _list(BuildContext context) {
    final l = Look.of(context);
    final linked = store.isLinked;
    Widget icon(IconData i, int hue, double size, Petal shape) => PopIn(
      scale: .2,
      turn: -.6,
      delay: hue * 60,
      curve: bouncy,
      child: Morph(
        shape,
        color: hues[hue],
        size: size,
        child: Icon(i, size: size * .46, color: ink),
      ),
    );
    return ListView(
      padding: EdgeInsets.only(top: 10, bottom: MediaQuery.paddingOf(context).bottom + 16),
      children: [
        ExcludeSemantics(
          child: SizedBox(
            height: 218,
            child: Center(
              child: SizedBox(
                width: 330,
                child: Stack(
                  children: [
                    Positioned(left: 10, top: 24, child: icon(Icons.smartphone, 0, 156, const Petal(6, .1))),
                    Positioned(right: 24, top: 0, child: icon(Icons.tablet_mac, 1, 118, const Petal(5, .12))),
                    Positioned(right: 78, bottom: 0, child: icon(Icons.phone_android, 2, 92, const Petal(4, .14))),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 22),
        Section(
          null,
          [
            ListTile(
              leading: const Icon(Icons.smartphone),
              title: const Text('This device'),
              subtitle: Text(linked ? 'Linked' : 'Your main phone'),
            ),
            for (final d in store.devices)
              ListTile(
                leading: const Icon(Icons.devices_other),
                title: Text(d.name),
                subtitle: Text(
                  d.isMain
                      ? 'Adds people and devices'
                      : d.isReady
                      ? 'Linked'
                      : 'Not in touch yet',
                ),
                trailing: linked
                    ? null
                    : TextButton(
                        onPressed: () async {
                          final ok = await confirm(
                            context,
                            'Remove ${d.name}?',
                            'It gets nothing new from now on. When it is next in touch, everything on it is erased. '
                                'If someone stole it and keeps it offline, its old chats stay on it behind its PIN.',
                            'Remove',
                          );
                          if (ok) await store.unlink(d);
                        },
                        child: Text('Remove', style: TextStyle(fontSize: 16, color: l.warn)),
                      ),
              ),
          ],
          note: linked
              ? 'To add or remove devices or people, use your main phone.'
              : 'Each device has its own keys. Old chats go to a new one over the internet, but old photos and files stay here. '
                    'If you ever use your recovery key, link your devices again.',
        ),
        if (!linked)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: FilledButton.icon(onPressed: () => _add(context), icon: const Icon(Icons.add), label: const Text('Link a device')),
          ),
      ],
    );
  }
}
