import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'look.dart';
import 'motion.dart';
import 'people.dart';
import 'start.dart';
import 'store.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage(this.store, {super.key});
  final ChatStore store;

  Future<void> _pin(BuildContext context, {bool decoy = false}) async {
    final pin = await Navigator.of(context).push<String>(GrowRoute(color: Look.of(context).raised, builder: (_) => NewPinPage(decoy: decoy)));
    if (pin == null) return;
    try {
      await store.setPin(pin, decoy: decoy);
      if (context.mounted) toast(context, decoy ? 'Decoy PIN set' : 'PIN set');
    } on MeshException catch (e) {
      if (context.mounted) {
        toast(context, e.code == 'Wait' ? 'You just changed it. Try again in a minute.' : 'That PIN did not work.');
      }
    }
  }

  Future<void> _relay(BuildContext context) async {
    final url = await showDialog<String>(context: context, builder: (_) => _RelayDialog(store.status?.relay ?? ''));
    if (url == null) return;
    try {
      await store.setRelay(url.isEmpty ? null : url);
    } on MeshException {
      if (context.mounted) toast(context, 'That address did not work. It has to start with https://');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Settings')),
    body: ListenableBuilder(listenable: store, builder: (context, _) => _list(context)),
  );

  Widget _list(BuildContext context) {
    final l = Look.of(context);
    final st = store.status;
    final hasPin = st?.hasPin ?? false;
    return ListView(
      padding: EdgeInsets.only(top: 8, bottom: MediaQuery.paddingOf(context).bottom + 12),
      children: [
        Section(
          'Lock',
          [
            ListTile(
              leading: const Icon(Icons.pin_outlined),
              title: Text(hasPin ? 'Change PIN' : 'Set a PIN'),
              onTap: () => _pin(context),
            ),
            if (hasPin) ...[
              ListTile(
                leading: const Icon(Icons.theater_comedy_outlined),
                title: const Text('Decoy PIN'),
                subtitle: const Text('Opens an empty app'),
                onTap: () => _pin(context, decoy: true),
              ),
              ListTile(leading: const Icon(Icons.lock_outline), title: const Text('Lock now'), onTap: store.lock),
            ],
          ],
          note: 'Messages still arrive while the app is locked. There is no way to recover a forgotten PIN.',
        ),
        Section('Connection', [
          ListTile(
            leading: const Icon(Icons.bluetooth),
            title: const Text('Bluetooth'),
            subtitle: Text(switch (st?.links ?? 0) {
              0 => 'No phones in range',
              1 => '1 phone connected',
              final n => '$n phones connected',
            }),
          ),
          ListTile(
            leading: const Icon(Icons.cloud_outlined),
            title: const Text('Internet relay'),
            subtitle: Text(st?.relay ?? 'Not set. Photos and files need one.'),
            onTap: () => _relay(context),
          ),
        ], note: 'This phone also passes on other people’s messages. It cannot read them.'),
        Section('Appearance', [
          for (final (key, name) in const [('system', 'Same as phone'), ('light', 'Light'), ('dark', 'Dark')])
            ListTile(
              title: Text(name),
              trailing: store.look == key ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary) : null,
              onTap: () => store.setLook(key),
            ),
        ]),
        Section(null, [
          ListTile(
            leading: Icon(Icons.delete_forever_outlined, color: l.warn),
            title: Text('Delete everything', style: TextStyle(color: l.warn)),
            onTap: () async {
              final ok = await confirm(
                context,
                'Delete everything?',
                'Your chats, contacts and identity are erased from this phone. There is no way back.',
                'Delete',
              );
              if (ok) await store.wipe();
            },
          ),
        ], note: 'Test version. The encryption has not been checked by outside experts, so don’t rely on it yet.'),
      ],
    );
  }
}

class _RelayDialog extends StatefulWidget {
  const _RelayDialog(this.now);
  final String now;

  @override
  State<_RelayDialog> createState() => _RelayDialogState();
}

class _RelayDialogState extends State<_RelayDialog> {
  late final _url = TextEditingController(text: widget.now);

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Internet relay'),
    content: TextField(
      controller: _url,
      autocorrect: false,
      keyboardType: TextInputType.url,
      decoration: const InputDecoration(hintText: 'https://', helperText: 'Leave empty to use only Bluetooth', helperMaxLines: 2),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      TextButton(onPressed: () => Navigator.pop(context, _url.text.trim()), child: const Text('Save')),
    ],
  );
}

/// Asks for a new PIN twice.
class NewPinPage extends StatefulWidget {
  const NewPinPage({super.key, required this.decoy});
  final bool decoy;

  @override
  State<NewPinPage> createState() => _NewPinPageState();
}

class _NewPinPageState extends State<NewPinPage> {
  String? _first;
  String? _error;

  void _done(String pin) {
    if (_first == null) {
      setState(() {
        _first = pin;
        _error = null;
      });
    } else if (_first == pin) {
      Navigator.pop(context, pin);
    } else {
      setState(() {
        _first = null;
        _error = 'They did not match. Start again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(),
    body: PinPad(
      title: _first == null ? (widget.decoy ? 'New decoy PIN' : 'New PIN') : 'Type it again',
      note: _error ?? '4 to 12 digits',
      isError: _error != null,
      onDone: _done,
    ),
  );
}
