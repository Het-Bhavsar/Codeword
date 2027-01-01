import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'languages.dart';
import 'look.dart';
import 'motion.dart';
import 'people.dart';
import 'store.dart';

class ExtrasPage extends StatefulWidget {
  const ExtrasPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<ExtrasPage> createState() => _ExtrasPageState();
}

class _ExtrasPageState extends State<ExtrasPage> {
  /// How much of a language has arrived, or null if none is on its way.
  double? _part;

  ChatStore get s => widget.store;

  Future<void> _pick() async {
    final code = await Navigator.of(context)
        .push(GrowRoute<String>(color: Look.of(context).raised, builder: (_) => LanguagePage(s.language)));
    if (code == null || code == s.language || !mounted) return;
    setState(() => _part = 0);
    try {
      await s.setLanguage(code, (p) => mounted ? setState(() => _part = p) : null);
    } catch (_) {
      if (mounted) toast(context, 'The language did not arrive. Check your internet and try again.');
    }
    if (mounted) setState(() => _part = null);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: s,
    builder: (context, _) {
      final l = Look.of(context);
      final on = s.language;
      final name = on == null ? null : languages.firstWhere((x) => x.$3 == on).$1;
      return Scaffold(
        appBar: AppBar(title: const Text('Extras')),
        body: SafeArea(
          top: false,
          bottom: false,
          child: ListView(
            padding: const EdgeInsets.only(top: 8, bottom: 30),
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(28, 4, 28, 22),
                child: Text(
                  'Nothing here runs unless you turn it on',
                  style: TextStyle(fontSize: 26, height: 1.15, fontWeight: FontWeight.w800),
                ),
              ),
              Section(
                'On this phone only',
                [
                  SwitchListTile(
                    secondary: const Icon(Icons.subtitles_outlined),
                    title: const Text('Voice notes as text'),
                    subtitle: Text(
                      _part != null
                          ? 'Getting the language, ${(_part! * 100).floor()}%'
                          : name ?? 'Downloads about 35 MB once. The sound never leaves the phone.',
                    ),
                    value: on != null || _part != null,
                    onChanged: _part != null ? null : (v) => v ? _pick() : s.setLanguage(null, (_) {}),
                  ),
                  if (on != null && _part == null) ...[
                    ListTile(
                      leading: const Icon(Icons.translate),
                      title: const Text('Language'),
                      subtitle: Text('$name. One at a time.'),
                      onTap: _pick,
                    ),
                    SwitchListTile(
                      secondary: const Icon(Icons.bolt_outlined),
                      title: const Text('Do it for every voice note'),
                      subtitle: const Text('As soon as it arrives. Uses more battery.'),
                      value: s.isWritingAll,
                      onChanged: s.setWritingAll,
                    ),
                  ],
                ],
                note: 'It gets words wrong, more in some languages than others. The download comes from GitHub, which sees your address and the language.',
              ),
              if (!s.isLinked)
                Section(
                  'Leaves this phone',
                  [
                    ListTile(
                      leading: Icon(Icons.extension_outlined, color: s.tool == null ? null : l.warn),
                      title: Text(s.tool == null ? 'Connect your own AI tool' : 'Your AI tool'),
                      subtitle: Text(
                        s.tool == null
                            ? 'Over MCP. You pick the chats, one by one.'
                            : switch (s.shareable.where((c) => c.isShared).length) {
                                0 => 'Gets no chats now',
                                1 => 'Gets new messages of 1 chat',
                                final n => 'Gets new messages of $n chats',
                              },
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => Navigator.of(context).push(GrowRoute<void>(color: l.raised, builder: (_) => ToolPage(s))),
                    ),
                  ],
                  note:
                      'What you share with a tool is no longer private, and the other person gets told. $appName itself has no AI in chats.',
                ),
            ],
          ),
        ),
      );
    },
  );
}

class LanguagePage extends StatelessWidget {
  const LanguagePage(this.now, {super.key});
  final String? now;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('What language?')),
    body: SafeArea(
      top: false,
      bottom: false,
      child: ListView.builder(
        itemCount: languages.length,
        itemBuilder: (context, i) {
          final (name, own, code, file) = languages[i];
          return ListTile(
            title: Text(name),
            subtitle: Text([if (own != name) own, '${packs[file]!.$1 ~/ 1000000} MB'].join(', ')),
            trailing: code == now ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary) : null,
            onTap: () => Navigator.pop(context, code),
          );
        },
      ),
    ),
  );
}

/// Which contact is the tool, and which chats it gets.
class ToolPage extends StatelessWidget {
  const ToolPage(this.store, {super.key});
  final ChatStore store;

  Future<void> _share(BuildContext context, Chat c, bool on) async {
    final who = store.titleOf(c);
    if (on &&
        !await confirm(
          context,
          'Share $who with your tool?',
          '$appName tells ${c.isGroup ? 'the group' : who} in the chat. Your tool gets the text of new messages from both sides. '
              'If one is edited or deleted later, the tool keeps its copy. Files, older messages and disappearing messages are not shared.',
          'Share and tell them',
        )) {
      return;
    }
    try {
      await store.setShared(c, on);
    } on MeshException {
      if (context.mounted) toast(context, 'That did not work.');
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      final tool = store.contacts[store.tool];
      return Scaffold(
        appBar: AppBar(title: const Text('Your AI tool')),
        body: SafeArea(
          top: false,
          bottom: false,
          child: ListView(
            padding: const EdgeInsets.only(top: 8, bottom: 30),
            children: tool == null
                ? [
                    const Section('On your computer', [
                      ListTile(leading: Text('1'), title: Text('Install codeword-mcp, from the source code of this app')),
                      ListTile(
                        leading: Text('2'),
                        title: Text('Add it here like a person: make an invitation, and give it to codeword-mcp add'),
                      ),
                      ListTile(leading: Text('3'), title: Text('Come back and choose it below')),
                    ]),
                    Section('Which contact is it?', [
                      for (final c in store.people)
                        ListTile(
                          title: Text(c.name),
                          onTap: () async {
                            final ok = await confirm(
                              context,
                              'Is ${c.name} your own tool?',
                              'Choose only the tool you installed yourself. It gets the chats you share next.',
                              'It’s my tool',
                            );
                            if (ok) await store.setTool(c.id);
                          },
                        ),
                      if (store.people.isEmpty) const ListTile(title: Text('No contacts yet')),
                    ]),
                  ]
                : [
                    Section('Chats it gets', [
                      for (final c in store.shareable)
                        SwitchListTile(title: Text(store.titleOf(c)), value: c.isShared, onChanged: (on) => _share(context, c, on)),
                      if (store.shareable.isEmpty) const ListTile(title: Text('No chats to share')),
                    ], note: 'Hidden chats are not listed and can’t be shared. Your tool can write to you, and to nobody else.'),
                    Section(null, [
                      ListTile(
                        leading: const Icon(Icons.link_off),
                        title: Text('Stop using ${tool.name}'),
                        subtitle: const Text('It keeps what it already got'),
                        onTap: () => store.setTool(null),
                      ),
                    ]),
                  ],
          ),
        ),
      );
    },
  );
}
