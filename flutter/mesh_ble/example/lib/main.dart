// A bare app for trying the Bluetooth library on real phones. It is a test
// tool, not the messenger: it keeps no chat history.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:mesh_ble/mesh_ble.dart';

void main() => runApp(const MaterialApp(title: 'Mesh test', home: TestPage()));

class TestPage extends StatefulWidget {
  const TestPage({super.key});

  @override
  State<TestPage> createState() => _TestPageState();
}

class _TestPageState extends State<TestPage> {
  final _mesh = MeshBle.instance;
  final _input = TextEditingController();
  final _lines = <String>[];
  StreamSubscription<MeshEvent>? _events;
  Timer? _poll;
  List<MeshContact> _contacts = [];
  List<MeshGroup> _groups = [];
  MeshStatus? _now;
  String _status = 'Not started';
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _try(() async {
      if (await _mesh.isSetUp()) await _start('');
    });
  }

  @override
  void dispose() {
    _events?.cancel();
    _poll?.cancel();
    _input.dispose();
    super.dispose();
  }

  void _say(String line) {
    if (!mounted) return;
    final t = TimeOfDay.now().format(context);
    setState(() => _lines.insert(0, '$t  $line'));
  }

  Future<void> _try(Future<void> Function() f) async {
    try {
      await f();
    } on MeshException catch (e) {
      _say('Failed: ${e.code}');
    }
  }

  Future<void> _start(String name) async {
    if (!await _mesh.askPermissions()) {
      _say('Bluetooth permission was refused');
      return;
    }
    await _mesh.start(name);
    _events = _mesh.events().listen(_onEvent);
    _poll = Timer.periodic(const Duration(seconds: 2), (_) => _try(_refresh));
    setState(() => _started = true);
    await _refresh();
  }

  Future<void> _refresh() async {
    final s = await _mesh.status();
    final c = s.isLocked ? <MeshContact>[] : await _mesh.contacts();
    final g = s.isLocked ? <MeshGroup>[] : await _mesh.groups();
    if (!mounted) return;
    setState(() {
      _status = '${s.links} phones connected, carrying ${s.carrying} messages';
      if (s.relay != null) _status += '\nRelay: ${s.relay}';
      _now = s;
      _contacts = c;
      _groups = g;
      if (s.isLocked) _lines.clear();
    });
  }

  void _onEvent(MeshEvent e) {
    _say(switch (e) {
      MeshMessage m => [
        '${m.name}${m.group == null ? '' : ' in a group'}: ${m.text}',
        if (m.file != null) 'File ${m.file!.name}, ${m.file!.size} bytes, on its way',
        ...m.warnings,
      ].join('\n   '),
      MeshChange c => '${c.kind.name} ${c.text}',
      MeshFileReady f => ['File arrived', ...f.warnings].join('\n   '),
      MeshGroupChanged _ => 'Groups changed',
      MeshLockedMessage _ => 'Something arrived. Unlock to see it',
      MeshDelivered d => 'Delivered ${d.messageId}',
      MeshExpired x => 'Gave up on ${x.messageId}',
      MeshUnreadable _ => 'A message could not be decrypted',
      MeshNearby n => '${n.name} is nearby',
      MeshRadioChanged r => 'Radio: ${r.what}',
    });
    _try(() async {
      if (e is MeshFileReady) {
        final data = await _mesh.openFile(e.stored);
        _say('Opened it: ${data?.length} bytes, ${data != null && _isTestFile(data) ? 'intact' : 'NOT the test file'}');
        await _mesh.deleteFile(e.stored);
      }
      await _mesh.acknowledge(e);
    });
  }

  Future<void> _copy(String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    _say('$what copied');
  }

  Future<void> _paste() async {
    final card = (await Clipboard.getData('text/plain'))?.text ?? '';
    // An answer to our own invitation finishes; anything else is an invitation.
    try {
      await _mesh.finish(card);
      _say('Contact added');
    } on MeshException {
      final r = await _mesh.accept(card);
      await _copy(r.card, 'Contact added. Answer');
    }
    await _refresh();
  }

  Future<void> _send(String to, Future<String> Function(String) send) async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final id = await send(text);
    _input.clear();
    _say('To $to: $text  ($id)');
  }

  static final _testFile = Uint8List.fromList(List.generate(300000, (i) => i * 7 + (i >> 8) & 0xFF));
  static bool _isTestFile(Uint8List d) =>
      d.length == _testFile.length && Iterable<int>.generate(d.length).every((i) => d[i] == _testFile[i]);

  /// Uses what is typed in the box, then empties it.
  Future<void> _typed(Future<void> Function(String) f, String done) async {
    final text = _input.text.trim();
    _input.clear();
    await f(text);
    _say(done);
    await _refresh();
  }

  List<Widget> _buttons() {
    Widget plain(String label, Future<void> Function() f) =>
        OutlinedButton(onPressed: () => _try(f), child: Text(label));
    Widget strong(String label, Future<void> Function() f) =>
        FilledButton(onPressed: () => _try(f), child: Text(label));
    if (!_started) {
      return [
        strong('Start', () async {
          final name = _input.text.trim();
          if (name.isEmpty) return;
          _input.clear();
          await _start(name);
        }),
      ];
    }
    if (_now?.isLocked ?? false) {
      return [strong('Unlock', () => _typed(_mesh.unlock, 'Unlocked'))];
    }
    return [
      plain('Copy invitation', () async => _copy(await _mesh.invite(), 'Invitation')),
      plain('Paste card', _paste),
      plain('Copy log', () async => _copy(await _mesh.log(), 'Log')),
      plain('Set relay', () => _typed((t) => _mesh.setRelay(t.isEmpty ? null : t), 'Relay set')),
      plain('New group', () => _typed((t) => _mesh.createGroup(t, [for (final c in _contacts) c.id]), 'Group made')),
      plain('Set PIN', () => _typed(_mesh.setPin, 'PIN set')),
      if (_now?.hasPin ?? false)
        plain('Lock', () async {
          await _mesh.lock();
          await _refresh();
        }),
      for (final c in _contacts) ...[
        strong('Send to ${c.name}', () => _send(c.name, (t) => _mesh.send(c.id, t))),
        plain('Test file to ${c.name}', () async {
          await _mesh.sendFile(_testFile, contact: c.id, name: 'test.bin', mime: 'application/octet-stream');
          _say('Sending a test file to ${c.name}');
        }),
      ],
      for (final g in _groups) strong('Send to ${g.name}', () => _send(g.name, (t) => _mesh.sendToGroup(g.id, t))),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Mesh test')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_status),
              TextField(
                controller: _input,
                decoration: InputDecoration(labelText: !_started
                      ? 'Your name'
                      : _now?.isLocked ?? false
                      ? 'PIN'
                      : 'Message, PIN, relay or group name'),
              ),
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: _buttons()),
              const Divider(),
              Expanded(
                child: ListView.builder(
                  itemCount: _lines.length,
                  itemBuilder: (_, i) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: SelectableText(_lines[i]),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
