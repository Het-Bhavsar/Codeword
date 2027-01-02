import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'code.dart';
import 'look.dart';
import 'motion.dart';
import 'people.dart';
import 'phone.dart';
import 'store.dart';

const _start = 'codeword-server:';

/// How to run one, for people.
final serverGuide = Uri.parse('https://github.com/Het-Bhavsar/Codeword/tree/main/server#readme');

/// The address in a join code, whatever was written around it.
String? serverIn(String text) => RegExp('$_start(https://[a-z0-9.-]+(?::\\d{1,5})?/[0-9a-f]{32})(?![0-9a-zA-Z])').firstMatch(text)?[1];

/// Shown where a person's code belongs.
const aServer = 'That is the code of a server, not of a person. It belongs in Settings, Server.';

String serverCode(String url) => '$_start$url';

/// Its name without the key, which is a secret.
String hostOf(String url) => Uri.tryParse(url)?.authority ?? url;

/// Which server this phone uses for the internet.
class ServerPage extends StatelessWidget {
  const ServerPage(this.store, {super.key});
  final ChatStore store;

  Future<void> _use(BuildContext context, String? url) async {
    final private = url != null && url != homeRelay;
    final others = store.devices.isEmpty ? '' : ' Do the same on your linked devices, or they stop getting messages.';
    final ok = await confirm(
      context,
      url == null
          ? 'Use only Bluetooth?'
          : private
          ? 'Use ${hostOf(url)}?'
          : 'Back to $appName’s server?',
      url == null
          ? 'Messages then reach only people nearby. Photos, files and usernames stop working.$others'
          : 'Over the internet, you then reach only people who use that server too. Everyone else only when they are nearby.$others',
      url == null ? 'Only Bluetooth' : 'Use it',
    );
    if (!ok) return;
    try {
      await store.setRelay(url);
    } on MeshException {
      if (context.mounted) toast(context, 'That did not work.');
    }
  }

  Future<void> _join(BuildContext context) async {
    final url = await Navigator.of(context).push<String>(GrowRoute(color: Look.of(context).raised, builder: (_) => JoinServer(store)));
    if (url != null && context.mounted) await _use(context, url);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final relay = store.status?.relay;
      final private = store.isPrivate;
      return Scaffold(
        appBar: AppBar(title: const Text('Server')),
        body: SafeArea(
          top: false,
          bottom: false,
          child: ListView(
            padding: const EdgeInsets.only(top: 8, bottom: 30),
            children: [
              Section(
                'This phone uses',
                [
                  ListTile(
                    leading: Icon(
                      relay == null
                          ? Icons.bluetooth
                          : private
                          ? Icons.dns_outlined
                          : Icons.cloud_outlined,
                    ),
                    title: Text(
                      relay == null
                          ? 'Only Bluetooth'
                          : private
                          ? hostOf(relay)
                          : '$appName’s server',
                    ),
                    subtitle: Text(
                      relay == null
                          ? 'Nothing goes over the internet'
                          : private
                          ? 'A private server. Nothing goes to $appName’s.'
                          : 'It passes on sealed messages and files it can’t read',
                    ),
                  ),
                  if (relay != null && private)
                    ListTile(
                      leading: const Icon(Icons.qr_code),
                      title: const Text('Let someone else join it'),
                      subtitle: const Text('Shows the join code'),
                      onTap: () => Navigator.of(context).push(GrowRoute<void>(color: sun, builder: (_) => ShareServer(relay))),
                    ),
                ],
                note: private
                    ? 'Whoever runs it can’t read your chats. They can see your internet address and when you use it.'
                          '${Theme.of(context).platform == TargetPlatform.iOS ? ' While $appName is closed, this iPhone can’t show new messages from a private server.' : ''}'
                    : null,
              ),
              Section('Change it', [
                ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(private ? 'Use another private server' : 'Use a private server'),
                  subtitle: const Text('Your own, or a friend’s'),
                  onTap: () => _join(context),
                ),
                if (relay != homeRelay)
                  ListTile(
                    leading: const Icon(Icons.cloud_outlined),
                    title: const Text('Use $appName’s server'),
                    onTap: () => _use(context, homeRelay),
                  ),
                if (relay != null)
                  ListTile(leading: const Icon(Icons.bluetooth), title: const Text('Use only Bluetooth'), onTap: () => _use(context, null)),
              ], note: 'To chat over the internet, both people have to use the same server.'),
              Section(null, [
                ListTile(
                  leading: const Icon(Icons.computer),
                  title: const Text('Run your own'),
                  subtitle: const Text('On Linux, Windows or a Mac. Opens the steps in your browser.'),
                  onTap: () => Phone.on.openLink(serverGuide),
                ),
              ]),
            ],
          ),
        ),
      );
    },
  );
}

/// Takes a join code. Closes with the address once a server answered there.
class JoinServer extends StatefulWidget {
  const JoinServer(this.store, {super.key});
  final ChatStore store;

  @override
  State<JoinServer> createState() => _JoinServerState();
}

class _JoinServerState extends State<JoinServer> {
  final _text = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _use() async {
    if (_busy) return;
    final url = serverIn(_text.text);
    if (url == null) {
      return setState(() => _error = 'That is not a join code. It starts with $_start');
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final answers = await Phone.on.isServer(url);
    if (!mounted) return;
    if (answers) return Navigator.pop(context, url);
    setState(() {
      _busy = false;
      _error = '${hostOf(url)} does not answer. Check that it is running, that the code is the newest one, and that you have internet.';
    });
  }

  Future<void> _scan() async {
    final seen = await Navigator.of(context).push<String>(GrowRoute(color: ink, builder: (_) => const _ScanServer()));
    if (seen == null || !mounted) return;
    _text.text = serverCode(seen);
    await _use();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Private server')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        children: [
          const Text('Use a server that you or a friend runs', style: TextStyle(fontSize: 26, height: 1.15, fontWeight: FontWeight.w800)),
          const SizedBox(height: 10),
          Text(
            'Everything you send over the internet then goes through it, and nothing through $appName’s. '
            'The server shows its join code when it starts.',
            style: TextStyle(fontSize: 17, height: 1.4, color: Look.of(context).faint),
          ),
          const SizedBox(height: 22),
          FilledButton.icon(
            onPressed: _busy ? null : _scan,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('Scan the join code'),
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _text,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              hintText: 'Or paste it here',
              errorText: _error,
              errorMaxLines: 6,
              suffixIcon: IconButton(
                tooltip: 'Paste',
                icon: const Icon(Icons.content_paste),
                onPressed: _busy
                    ? null
                    : () async {
                        _text.text = (await Clipboard.getData('text/plain'))?.text ?? '';
                        await _use();
                      },
              ),
            ),
            onSubmitted: (_) => _use(),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56), foregroundColor: Look.of(context).text),
            onPressed: _busy ? null : _use,
            child: Text(_busy ? 'Looking for it…' : 'Continue', style: const TextStyle(fontSize: 17)),
          ),
          const SizedBox(height: 18),
          TextButton(
            onPressed: () => Phone.on.openLink(serverGuide),
            child: Text(
              'How do I run one?',
              style: TextStyle(color: Look.of(context).text, fontSize: 17, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    ),
  );
}

class _ScanServer extends StatefulWidget {
  const _ScanServer();

  @override
  State<_ScanServer> createState() => _ScanServerState();
}

class _ScanServerState extends State<_ScanServer> {
  String? _error;
  bool _done = false;

  void _seen(String text) {
    if (_done) return;
    final url = serverIn(text);
    if (url == null) return setState(() => _error = 'That is another kind of code.');
    _done = true;
    HapticFeedback.heavyImpact();
    Navigator.pop(context, url);
  }

  @override
  Widget build(BuildContext context) => CodeStage(
    code: null,
    isScanning: true,
    onSeen: _seen,
    onRefused: () => setState(() => _error = noCamera),
    title: 'Point at the join code',
    note: 'It is in the window where the server runs, or on the phone of someone who uses it.',
    error: _error,
  );
}

/// Lets others join the server that this phone uses.
class ShareServer extends StatelessWidget {
  const ShareServer(this.url, {super.key});
  final String url;

  @override
  Widget build(BuildContext context) => Theme(
    data: sunTheme(),
    child: Builder(
      builder: (context) => Scaffold(
        appBar: AppBar(title: const Text('Join code')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            children: [
              Center(
                child: ClipRRect(borderRadius: BorderRadius.circular(30), child: QrCodeView(serverCode(url), size: 220)),
              ),
              const SizedBox(height: 20),
              Text(
                hostOf(url),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 24, height: 1.2, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              const Text(
                'On the other phone: Settings, Server, Use a private server. Give it only to people who may use this server.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 17, height: 1.35),
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: serverCode(url)));
                  toast(context, 'Copied');
                },
                icon: const Icon(Icons.copy),
                label: const Text('Copy it'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
