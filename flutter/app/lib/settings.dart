import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'devices.dart';
import 'extras.dart';
import 'help.dart';
import 'look.dart';
import 'motion.dart';
import 'move.dart';
import 'names.dart';
import 'people.dart';
import 'profile.dart';
import 'setup.dart';
import 'start.dart';
import 'store.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage(this.store, {super.key});
  final ChatStore store;

  Future<void> _pin(BuildContext context, {bool decoy = false}) async {
    if (!await _allowed(context) || !context.mounted) return;
    final pin = await Navigator.of(context).push<String>(
      GrowRoute(
        color: Look.of(context).raised,
        builder: (context) => Scaffold(
          appBar: AppBar(),
          body: SafeArea(
            top: false,
            bottom: false,
            child: NewPin(
              isDecoy: decoy,
              note: decoy ? 'Give this one if someone forces you. It opens an empty app.' : '',
              onDone: (pin) => Navigator.pop(context, pin),
            ),
          ),
        ),
      ),
    );
    if (pin == null) return;
    final hadFace = store.biometrics?.isOn ?? false;
    try {
      await store.setPin(pin, decoy: decoy);
      if (context.mounted) {
        final lostFace = hadFace && !(store.biometrics?.isOn ?? false);
        toast(
          context,
          '${decoy ? 'Decoy PIN set' : 'PIN set'}.'
          '${lostFace ? ' ${store.biometrics?.name ?? 'Face or fingerprint'} is off now${decoy ? ', because it would open your real chats' : ''}.' : ''}',
        );
      }
    } on MeshException catch (e) {
      if (context.mounted) {
        toast(context, e.code == 'Wait' ? 'You just changed it. Try again in a minute.' : 'That PIN did not work.');
      }
    }
  }

  Future<bool> _allowed(BuildContext context) async => !(store.status?.hasPin ?? false) || await askPin(context, store) != null;

  Future<void> _face(BuildContext context, bool on) async {
    if (!on) return store.turnOffFace();
    final name = store.biometrics!.name;
    final ok = await confirm(
      context,
      'Open with $name?',
      'Someone can hold the phone to your face or finger against your will. That opens your real chats, also if you have a decoy PIN.',
      'Turn on',
    );
    if (!ok || !context.mounted) return;
    final pin = await askPin(context, store);
    if (pin != null) await store.turnOnFace(pin);
  }

  Future<void> _newKey(BuildContext context) async {
    if (!await _allowed(context) || !context.mounted) return;
    await Navigator.of(context).push(
      GrowRoute<void>(
        color: Look.of(context).raised,
        builder: (context) => Scaffold(
          appBar: AppBar(),
          body: SafeArea(child: RecoveryKey(store, onDone: () => Navigator.pop(context))),
        ),
      ),
    );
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
    body: SafeArea(
      top: false,
      bottom: false,
      child: ListenableBuilder(listenable: store, builder: (context, _) => _list(context)),
    ),
  );

  Widget _list(BuildContext context) {
    final l = Look.of(context);
    final st = store.status;
    final hasPin = st?.hasPin ?? false;
    return ListView(
      padding: EdgeInsets.only(top: 8, bottom: MediaQuery.paddingOf(context).bottom + 12),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
          child: Press(
            onTap: () => Navigator.of(context).push(GrowRoute<void>(color: l.raised, builder: (_) => ProfilePage(store))),
            label: 'Your profile',
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: l.raised, borderRadius: BorderRadius.circular(34)),
              child: Row(
                spacing: 16,
                children: [
                  Avatar(st?.name ?? '', picture: store.myFace, seed: 0, size: 76),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(st?.name ?? '', style: const TextStyle(fontSize: 23, height: 1.15, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 3),
                        Text(
                          store.me.bio.isEmpty ? 'Add a picture or a line about you' : store.me.bio,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: l.faint, fontSize: 16, height: 1.3),
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.edit_outlined, color: l.faint),
                ],
              ),
            ),
          ),
        ),
        if (store.names.isOn)
          Section(null, [
            ListTile(
              leading: Icon(Icons.alternate_email, color: store.names.isWrong ? l.warn : null),
              title: const Text('Username'),
              subtitle: Text(
                store.names.isWrong
                    ? 'Someone may be pretending to be you'
                    : store.names.mine == null
                    ? 'None. Let people find you by one.'
                    : '@${store.names.mine}',
              ),
              onTap: () => Navigator.of(context).push(GrowRoute<void>(color: l.raised, builder: (_) => NamePage(store))),
            ),
          ]),
        Section(
          'Lock',
          [
            ListTile(leading: const Icon(Icons.pin_outlined), title: Text(hasPin ? 'Change PIN' : 'Set a PIN'), onTap: () => _pin(context)),
            if (hasPin) ...[
              if (store.biometrics case final b?)
                SwitchListTile(
                  secondary: Icon(faceIcon(b)),
                  title: Text('Open with ${b.name.startsWith('Face or') ? 'face or fingerprint' : b.name}'),
                  value: b.isOn,
                  onChanged: (on) => _face(context, on),
                ),
              ListTile(
                leading: const Icon(Icons.timer_outlined),
                title: const Text('Lock when I leave'),
                subtitle: Text(_afters.firstWhere((a) => a.$1 == store.lockAfter, orElse: () => _afters[1]).$2),
                onTap: () => showModalBottomSheet<void>(
                  context: context,
                  builder: (sheet) => SafeArea(
                    left: false,
                    right: false,
                    minimum: const EdgeInsets.symmetric(vertical: 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final (seconds, name) in _afters)
                          ListTile(
                            title: Text(name),
                            trailing: store.lockAfter == seconds ? const Icon(Icons.check) : null,
                            onTap: () {
                              Navigator.pop(sheet);
                              store.setLockAfter(seconds);
                            },
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.theater_comedy_outlined),
                title: const Text('Decoy PIN'),
                subtitle: const Text('Opens an empty app'),
                onTap: () => _pin(context, decoy: true),
              ),
              ListTile(leading: const Icon(Icons.lock_outline), title: const Text('Lock now'), onTap: store.lock),
            ],
          ],
          note:
              'Messages still arrive while the app is locked. If you forget your PIN, the only way back is to delete everything '
              'and use your recovery key. Your chats are gone then.',
        ),
        Section(null, [
          ListTile(
            leading: const Icon(Icons.devices_outlined),
            title: const Text('Your devices'),
            subtitle: Text(
              st?.isLinked ?? false
                  ? 'Linked to your main phone'
                  : store.devices.isEmpty
                  ? 'Use your account on a tablet or second phone'
                  : store.devices.map((d) => d.name).join(', '),
            ),
            onTap: () => Navigator.of(context).push(GrowRoute<void>(color: l.raised, builder: (_) => DevicesPage(store))),
          ),
          ListTile(
            leading: const Icon(Icons.move_up),
            title: const Text('Move to a new phone'),
            subtitle: const Text('Takes your chats, files and people along'),
            onTap: () => moveAway(context, store),
          ),
        ]),
        if (!(st?.isLinked ?? false))
          Section('If you lose this phone', [
            ListTile(
              leading: Icon(Icons.key, color: st?.hasRecovery ?? true ? null : l.warn),
              title: Text(st?.hasRecovery ?? true ? 'Make a new recovery key' : 'Make a recovery key'),
              subtitle: Text(
                st?.hasRecovery ?? true
                    ? 'The old words stop working with new backups'
                    : 'You have none. Without it, a lost phone is a lost account.',
              ),
              onTap: () => _newKey(context),
            ),
            if (st?.hasRecovery ?? false)
              ListTile(
                leading: const Icon(Icons.save_alt),
                title: const Text('Save the backup file'),
                subtitle: const Text('Again after you add people'),
                onTap: () => saveCopy(context, store),
              ),
          ], note: 'The key brings back your account, contacts and groups. Chats stay only on this phone.'),
        Section('Emergency', [
          ListTile(
            leading: Icon(Icons.campaign_outlined, color: l.warn),
            title: const Text('Call for help nearby'),
            subtitle: const Text('Over Bluetooth, without internet'),
            onTap: () => openHelp(context, store),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.notifications_active_outlined),
            title: const Text('Show calls from others'),
            value: store.isHelpOn,
            onChanged: store.setHelpOn,
          ),
        ], note: 'You can also call from the lock screen. Your phone always passes calls on.'),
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
          if (store.wakes case final on?)
            SwitchListTile(
              secondary: const Icon(Icons.notifications_outlined),
              title: const Text('Tell me when the app is closed'),
              subtitle: Text(
                on && !(st?.isWoken ?? false)
                    ? 'Your relay can’t do this yet, or there is no internet'
                    : 'Apple shows “New message”. It learns when, but not from whom or what.',
              ),
              value: on,
              onChanged: store.setWakes,
            ),
          // iPhones have no Tor app that offers a way in for others.
          if (!hasTor)
            const ListTile(
              enabled: false,
              leading: Icon(Icons.layers_outlined),
              title: Text('Send through Tor'),
              subtitle: Text('Hides your address from the relay'),
              trailing: Text('Coming soon', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
            )
          else if (Theme.of(context).platform == TargetPlatform.android)
            SwitchListTile(
              secondary: const Icon(Icons.layers_outlined),
              title: const Text('Send through Tor'),
              subtitle: const Text('Hides your address from the relay. Slower, and blocked on some networks.'),
              value: st?.isTorOn ?? false,
              onChanged: (on) async {
                if (!on ||
                    await confirm(
                      context,
                      'Send through Tor?',
                      'This needs the free app Orbot, switched on. While Orbot is off, nothing goes over the internet. Bluetooth keeps working.',
                      'Turn on',
                    )) {
                  await store.setTor(on);
                }
              },
            ),
        ], note: 'This phone also passes on other people’s messages. It cannot read them.'),
        Section(null, [
          ListTile(
            leading: const Icon(Icons.extension_outlined),
            title: const Text('Extras'),
            subtitle: const Text('Voice notes as text, and your own AI tool'),
            onTap: () => Navigator.of(context).push(GrowRoute<void>(color: l.raised, builder: (_) => ExtrasPage(store))),
          ),
        ]),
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
                store.isLinked ? 'Your chats are erased from this device. Your main phone keeps everything.' : 'Your chats, contacts and account are erased from this phone. Chats never come back. The account does only if you have your recovery key and a copy of the backup file somewhere else.',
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

const _afters = [(0, 'At once'), (60, 'After 1 minute'), (300, 'After 5 minutes'), (-1, 'Never')];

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

/// Asks for the PIN again before something that could lock its owner out.
/// Null if they went back.
Future<String?> askPin(BuildContext context, ChatStore store, {String title = 'First, your PIN now'}) =>
    Navigator.of(context).push<String>(GrowRoute(color: Look.of(context).raised, builder: (_) => _AskPin(store, title)));

class _AskPin extends StatefulWidget {
  const _AskPin(this.store, this.title);
  final ChatStore store;
  final String title;

  @override
  State<_AskPin> createState() => _AskPinState();
}

class _AskPinState extends State<_AskPin> {
  String? _error;
  bool _busy = false;

  Future<void> _done(String pin) async {
    setState(() => _busy = true);
    final e = await widget.store.checkPin(pin);
    if (!mounted) return;
    if (e == null) return Navigator.pop(context, pin);
    setState(() {
      _busy = false;
      _error = e;
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(),
    body: SafeArea(
      top: false,
      bottom: false,
      child: PinPad(title: widget.title, note: _error, isError: _error != null, isBusy: _busy, onDone: _done),
    ),
  );
}
