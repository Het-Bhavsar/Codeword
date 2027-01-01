import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'home.dart';
import 'look.dart';
import 'motion.dart';
import 'people.dart';
import 'store.dart';

/// What to say about a code from the engine or the server.
String _why(String code) => switch (code) {
  'offline' => 'No internet, or the username server is down. Try again later.',
  'taken' => 'Someone has that one, or had it in the last three months.',
  'nobody' => 'Nobody has that username. Check every letter and number.',
  'busy' => 'They have too many requests waiting. Try again in a few days.',
  'BadName' => 'A username is 3 to 20 letters, a dot, and 2 to 6 numbers. Like leela.2741',
  'OwnName' => 'That is your own username.',
  'HasLink' => 'No links here. They could be a trap, so requests can’t have any.',
  'TooLong' => 'That is too long.',
  'TooMany' => 'You have 10 requests waiting. Wait for an answer first.',
  _ => 'That did not work. Check that your phone’s clock is right.',
};

/// Does something at the server, and waits for what came of it.
mixin _Asking<T extends StatefulWidget> on State<T> {
  ChatStore get s;
  StreamSubscription<MeshNameEvent>? _news;
  Timer? _late;
  bool busy = false;
  String? error;

  void onNews(MeshNameEvent e);

  @override
  void initState() {
    super.initState();
    _news = s.nameNews.listen((e) => mounted ? onNews(e) : null);
  }

  @override
  void dispose() {
    _news?.cancel();
    _late?.cancel();
    super.dispose();
  }

  void fail(String code) {
    _late?.cancel();
    setState(() {
      busy = false;
      error = _why(code);
    });
  }

  void done() {
    _late?.cancel();
    setState(() => busy = false);
  }

  Future<void> ask(Future<void> Function() job) async {
    setState(() {
      busy = true;
      error = null;
    });
    _late?.cancel();
    _late = Timer(const Duration(seconds: 40), () => fail('offline'));
    try {
      await job();
    } on MeshException catch (e) {
      if (mounted) fail(e.code);
    }
  }
}

class _NameField extends StatelessWidget {
  const _NameField(this.text, {required this.error, required this.onDone});
  final TextEditingController text;
  final String? error;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => TextField(
    controller: text,
    autofocus: true,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    keyboardType: TextInputType.visiblePassword,
    textInputAction: TextInputAction.done,
    inputFormatters: [
      FilteringTextInputFormatter.allow(RegExp('[a-zA-Z0-9.@]')),
      TextInputFormatter.withFunction((_, n) => n.copyWith(text: n.text.toLowerCase())),
    ],
    style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
    decoration: InputDecoration(
      prefixText: '@',
      prefixStyle: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700),
      hintText: 'leela.2741',
      errorText: error,
      errorMaxLines: 3,
    ),
    onSubmitted: (_) => onDone(),
  );
}

Widget _busy(String label, bool isBusy) =>
    isBusy ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 3)) : Text(label);

/// Finding someone by username, and asking them to chat.
class FindPage extends StatefulWidget {
  const FindPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<FindPage> createState() => _FindPageState();
}

class _FindPageState extends State<FindPage> with _Asking {
  final _name = TextEditingController(), _words = TextEditingController();
  String? _found;
  bool _changed = false, _sent = false;

  @override
  ChatStore get s => widget.store;

  @override
  void dispose() {
    _name.dispose();
    _words.dispose();
    super.dispose();
  }

  @override
  void onNews(MeshNameEvent e) {
    if (!busy) return;
    switch (e.what) {
      case 'found':
        done();
        setState(() {
          _found = e.name;
          _changed = e.isChanged;
        });
      case 'sent':
        HapticFeedback.mediumImpact();
        done();
        setState(() => _sent = true);
      case 'offline' when _found != null:
        // It is kept, and goes out by itself.
        done();
        setState(() => _sent = true);
      case 'offline' || 'nobody' || 'busy' || 'refused':
        fail(e.what);
    }
  }

  void _look() => ask(() => s.mesh.findName(_name.text));
  void _send() => ask(() => s.askByName(_words.text));

  @override
  Widget build(BuildContext context) {
    final name = _found;
    final l = Look.of(context);
    Widget big(String t) => Text(
      t,
      textAlign: TextAlign.center,
      style: const TextStyle(fontSize: 30, height: 1.14, fontWeight: FontWeight.w800),
    );
    return Scaffold(
      appBar: AppBar(title: Text(name == null ? 'Find by username' : '')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          children: [
            if (name == null) ...[
              _NameField(_name, error: error, onDone: _look),
              const SizedBox(height: 16),
              FilledButton(onPressed: busy ? null : _look, child: _busy('Find', busy)),
              const SizedBox(height: 20),
              Text(
                'Ask them for it. There is no list to search, and you have to type all of it.',
                style: TextStyle(color: l.text, fontSize: 16, height: 1.4),
              ),
            ] else ...[
              const SizedBox(height: 12),
              Center(
                child: PopIn(
                  key: ValueKey(_sent),
                  scale: .3,
                  turn: -.6,
                  curve: bouncy,
                  child: Morph(
                    const Petal(6, .1),
                    color: ink,
                    size: 150,
                    child: Icon(_sent ? Icons.send : Icons.alternate_email, color: sun, size: 70),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              big(_sent ? 'Request sent' : '@$name'),
              const SizedBox(height: 16),
              if (_sent) ...[
                Text(
                  'If @$name says yes within three days, the chat appears by itself. You won’t be told if they say no.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: l.text, fontSize: 17, height: 1.4),
                ),
                const SizedBox(height: 28),
                FilledButton(onPressed: () => Navigator.pop(context), child: const Text('OK')),
              ] else ...[
                Notice(
                  _changed
                      ? 'This username has different keys than last time. They may have a new phone, or someone may be pretending to be them. '
                            'Ask them another way first.'
                      : 'Anyone can pick any username. Before you share anything private, compare safety numbers in person or on a call.',
                ),
                const SizedBox(height: 18),
                TextField(
                  controller: _words,
                  maxLength: 120,
                  maxLines: 3,
                  minLines: 1,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(hintText: 'Say who you are (optional)', errorText: error, errorMaxLines: 3),
                ),
                const SizedBox(height: 8),
                FilledButton(onPressed: busy ? null : _send, child: _busy('Ask to chat', busy)),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: busy ? null : () => setState(() => _found = error = null),
                  child: Text('Not the right person', style: TextStyle(color: l.text, fontSize: 17)),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

/// This person's own username.
class NamePage extends StatefulWidget {
  const NamePage(this.store, {super.key});
  final ChatStore store;

  @override
  State<NamePage> createState() => _NamePageState();
}

class _NamePageState extends State<NamePage> with _Asking {
  final _name = TextEditingController();
  bool _changing = false;

  @override
  ChatStore get s => widget.store;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  void onNews(MeshNameEvent e) {
    if (!busy) return;
    switch (e.what) {
      case 'reserved' || 'released':
        HapticFeedback.mediumImpact();
        done();
        setState(() => _changing = false);
        _name.clear();
      case 'offline' || 'taken' || 'busy' || 'refused' || 'nobody':
        fail(e.what);
    }
  }

  void _reserve() => ask(() => s.mesh.reserveName(_name.text));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: s,
    builder: (context, _) {
      final l = Look.of(context);
      final mine = s.names.mine;
      final shows = mine != null && !_changing;
      return Scaffold(
        appBar: AppBar(),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      shows ? '@$mine' : 'Let people find you',
                      style: const TextStyle(fontSize: 33, height: 1.14, fontWeight: FontWeight.w800),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      shows
                          ? 'Anyone who knows it can ask to chat. Nothing happens until you say yes.'
                          : 'Pick a username. Anyone who knows all of it can ask to chat, and there is no list to browse.',
                      style: TextStyle(color: l.faint, fontSize: 17, height: 1.38),
                    ),
                    const SizedBox(height: 20),
                    if (s.names.isWrong)
                      const Padding(
                        padding: EdgeInsets.only(bottom: 16),
                        child: Notice(
                          'The username server gives out keys for your name that are not yours. Someone may be pretending to be you. '
                          'Tell your friends, and compare safety numbers with anyone you met through it.',
                        ),
                      ),
                    if (shows) ...[
                      FilledButton.icon(
                        onPressed: () {
                          Clipboard.setData(ClipboardData(text: '@$mine'));
                          toast(context, 'Copied');
                        },
                        icon: const Icon(Icons.copy),
                        label: const Text('Copy'),
                      ),
                      if (error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Text(error!, style: TextStyle(color: l.warn, fontSize: 16)),
                        ),
                    ] else ...[
                      _NameField(_name, error: error, onDone: _reserve),
                      const SizedBox(height: 14),
                      FilledButton(onPressed: busy ? null : _reserve, child: _busy('Reserve it', busy)),
                    ],
                  ],
                ),
              ),
              if (shows)
                Section(null, [
                  ListTile(
                    leading: const Icon(Icons.edit_outlined),
                    title: const Text('Change it'),
                    onTap: () => setState(() => _changing = true),
                  ),
                  ListTile(
                    leading: Icon(Icons.delete_outline, color: l.warn),
                    title: Text('Give it up', style: TextStyle(color: l.warn)),
                    onTap: () async {
                      final ok = await confirm(
                        context,
                        'Give up @$mine?',
                        'Nobody can find you by it any more. Your chats stay. After three months someone else can take it.',
                        'Give it up',
                      );
                      if (ok && mounted) await ask(s.mesh.releaseName);
                    },
                  ),
                ]),
              Section(null, [
                for (final (i, t) in const [
                  (
                    Icons.visibility_outlined,
                    'The server gets a scrambled form of your username, not your name, contacts or chats. Someone determined can still guess easy usernames and test them.',
                  ),
                  (Icons.pin_outlined, 'Four or more numbers make you much harder to find by guessing.'),
                  (Icons.sync_problem, 'Your phone looks itself up each day, and warns you if the server hands out someone else’s keys.'),
                ])
                  ListTile(
                    leading: Icon(i),
                    title: Text(t, style: const TextStyle(fontSize: 16, height: 1.3)),
                  ),
              ]),
            ],
          ),
        ),
      );
    },
  );
}

/// People who asked to chat.
class AskedPage extends StatelessWidget {
  const AskedPage(this.store, {super.key});
  final ChatStore store;

  Future<void> _yes(BuildContext context, MeshNameRequest r) async {
    final nav = Navigator.of(context);
    try {
      final c = await store.acceptName(r);
      if (!nav.mounted) return;
      if (store.names.asked.isEmpty) nav.pop();
      openChat(nav.context, store, c);
    } on MeshException {
      if (context.mounted) toast(context, 'That request no longer works. Ask them to send it again.');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final l = Look.of(context);
      final all = store.names.asked;
      return Scaffold(
        appBar: AppBar(title: const Text('Wants to chat')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              if (all.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 90),
                  child: Text(
                    'Nobody is waiting',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: l.faint, fontSize: 18),
                  ),
                ),
              for (final r in all)
                Container(
                  key: ValueKey(r.id),
                  margin: const EdgeInsets.only(bottom: 14),
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(color: l.raised, borderRadius: BorderRadius.circular(34)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        spacing: 14,
                        children: [
                          Avatar(r.name, seed: r.id.codeUnits.fold(1, (a, b) => a + b), size: 62),
                          Expanded(
                            child: Text(r.name, style: const TextStyle(fontSize: 24, height: 1.15, fontWeight: FontWeight.w800)),
                          ),
                        ],
                      ),
                      if (r.text.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(r.text, style: const TextStyle(fontSize: 18, height: 1.35)),
                        ),
                      const SizedBox(height: 16),
                      Row(
                        spacing: 10,
                        children: [
                          Expanded(
                            child: FilledButton(onPressed: () => _yes(context, r), child: const Text('Say yes')),
                          ),
                          Expanded(
                            child: TextButton(
                              onPressed: () => store.declineName(r),
                              child: Text(
                                'No',
                                style: TextStyle(color: l.text, fontSize: 18, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              if (all.isNotEmpty) const Notice('They chose this name themselves, and could be anyone. If you say no, they are not told.'),
            ],
          ),
        ),
      );
    },
  );
}
