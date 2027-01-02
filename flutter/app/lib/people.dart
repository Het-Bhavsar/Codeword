import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';
import 'package:qr/qr.dart';

import 'code.dart';
import 'home.dart';
import 'look.dart';
import 'media.dart';
import 'motion.dart';
import 'phone.dart';
import 'server.dart';
import 'store.dart';

class QrCodeView extends StatelessWidget {
  const QrCodeView(this.text, {super.key, this.size = 250});
  final String text;
  final double size;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'QR code',
    child: Container(
      // Scanners need dark on white with a margin, also in dark mode.
      color: Colors.white,
      padding: const EdgeInsets.all(22),
      child: CustomPaint(size: Size.square(size), painter: _QrPainter(text)),
    ),
  );
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.text) : image = QrImage(QrCode(payload: QrPayload.fromString(text), errorCorrectLevel: QrErrorCorrectLevel.low));
  final String text;
  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final n = image.moduleCount;
    final d = size.width / n;
    final p = Path();
    for (var y = 0; y < n; y++) {
      for (var x = 0; x < n; x++) {
        if (image.isDark(y, x)) p.addRect(Rect.fromLTWH(x * d, y * d, d + .3, d + .3));
      }
    }
    canvas.drawPath(p, Paint()..color = Colors.black);
  }

  @override
  bool shouldRepaint(_QrPainter old) => old.text != text;
}

/// Adding someone: one shows a code, the other answers with theirs.
class AddPage extends StatefulWidget {
  const AddPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<AddPage> createState() => _AddPageState();
}

class _AddPageState extends State<AddPage> {
  final _paste = TextEditingController();
  String? _code;
  String? _answerFor;
  bool _hasTwin = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.store.mesh.invite().then(
      (c) => mounted && _answerFor == null ? setState(() => _code = c) : null,
      onError: (Object e) => mounted ? setState(() => _error = 'Could not make a code.') : null,
    );
  }

  @override
  void dispose() {
    _paste.dispose();
    super.dispose();
  }

  Future<void> _use() async {
    final code = findCode(_paste.text);
    if (code.isEmpty) return;
    if (serverIn(code) != null) return setState(() => _error = aServer);
    try {
      final r = await widget.store.useCode(code);
      _paste.clear();
      if (!mounted) return;
      final name = widget.store.nameOf(r.contact);
      if (r.answer == null) {
        final chat = widget.store.chatWith(contact: r.contact);
        final nav = Navigator.of(context)..pop();
        toast(nav.context, '$name added');
        openChat(nav.context, widget.store, chat);
        return;
      }
      setState(() {
        _code = r.answer;
        _answerFor = name;
        _error = null;
        _hasTwin = widget.store.twinOf(r.contact) != null;
      });
    } on MeshException {
      if (mounted) setState(() => _error = 'That code did not work. It may be cut off or already used.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final code = _code;
    return Scaffold(
      appBar: AppBar(title: const Text('Add someone')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          children: [
            Text(
              _answerFor == null
                  ? '1. Send your code to the other person.'
                  : '$_answerFor is added. Now send this answer back, so they can add you.',
              style: const TextStyle(fontSize: 21, height: 1.25, fontWeight: FontWeight.w700),
            ),
            if (_hasTwin)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Notice(
                  'You already have $_answerFor, with a different key. If this is meant to be the same person, '
                  'ask them in person or on a call before you trust it.',
                ),
              ),
            const SizedBox(height: 16),
            Center(
              child: code == null
                  ? const SizedBox.square(dimension: 150, child: Center(child: CircularProgressIndicator()))
                  : PopIn(
                      key: ValueKey(code),
                      scale: .2,
                      turn: -.5,
                      curve: bouncy,
                      child: const Morph(
                        Petal(6, .1),
                        color: ink,
                        size: 150,
                        child: Icon(Icons.key, color: sun, size: 70),
                      ),
                    ),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: code == null
                  ? null
                  : () {
                      Clipboard.setData(ClipboardData(text: code));
                      toast(context, 'Copied. It works once, for one person.');
                    },
              icon: const Icon(Icons.copy),
              label: Text(_answerFor == null ? 'Copy my code' : 'Copy the answer'),
            ),
            const SizedBox(height: 8),
            Builder(
              builder: (here) => OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(56), foregroundColor: ink),
                onPressed: code == null
                    ? null
                    : () async {
                        final s = widget.store..isPicking = true;
                        try {
                          await Phone.on.shareText(
                            'Add me in $appName. Copy this whole message, then open Add someone > They’re far away > Paste.\n\n$code',
                            placeOf(here)()!,
                          );
                        } finally {
                          s.isPicking = false;
                        }
                      },
                icon: const Icon(Icons.ios_share),
                label: const Text('Send it with another app', style: TextStyle(fontSize: 17)),
              ),
            ),
            if (_answerFor == null) ...[
              const SizedBox(height: 28),
              const Text('2. Paste the code they send you.', style: TextStyle(fontSize: 21, height: 1.25, fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              TextField(
                controller: _paste,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  hintText: 'Their code',
                  errorText: _error,
                  errorMaxLines: 3,
                  suffixIcon: IconButton(
                    tooltip: 'Paste',
                    icon: const Icon(Icons.content_paste),
                    onPressed: () async {
                      _paste.text = (await Clipboard.getData('text/plain'))?.text ?? '';
                      await _use();
                    },
                  ),
                ),
                onSubmitted: (_) => _use(),
              ),
            ],
            const SizedBox(height: 20),
            Text(
              'The other app could swap the code on the way, so compare safety numbers afterwards: '
              'open the chat and tap the name.',
              style: TextStyle(color: l.text, fontSize: 16, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }
}

class NewGroupPage extends StatefulWidget {
  const NewGroupPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<NewGroupPage> createState() => _NewGroupPageState();
}

class _NewGroupPageState extends State<NewGroupPage> {
  final _name = TextEditingController();
  final _picked = <int>{};

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _make() async {
    try {
      final c = await widget.store.newGroup(_name.text.trim(), _picked.toList());
      if (!mounted) return;
      final nav = Navigator.of(context)..pop();
      openChat(nav.context, widget.store, c);
    } on MeshException catch (e) {
      if (mounted) toast(context, 'Could not make the group (${e.code}).');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('New group')),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: TextField(
                    controller: _name,
                    maxLength: 40,
                    decoration: const InputDecoration(hintText: 'Group name', counterText: ''),
                  ),
                ),
                AnimatedSize(
                  duration: ms(context, 300),
                  curve: Curves.easeOutCubic,
                  child: _picked.isEmpty
                      ? const SizedBox(width: double.infinity)
                      : SizedBox(
                          height: 84,
                          child: Center(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              padding: const EdgeInsets.symmetric(horizontal: 16),
                              child: Row(
                                spacing: 6,
                                children: [
                                  for (final id in _picked)
                                    PopIn(
                                      key: ValueKey(id),
                                      scale: 0,
                                      turn: -2,
                                      curve: bouncy,
                                      child: Avatar(
                                        widget.store.nameOf(id),
                                        picture: widget.store.faceOf(id),
                                        seed: id,
                                        size: 64,
                                        isChecked: widget.store.isChecked(id),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                ),

                for (final c in widget.store.people)
                  CheckboxListTile(
                    value: _picked.contains(c.id),
                    secondary: Avatar(
                      c.name,
                      picture: widget.store.faceOf(c.id),
                      seed: c.id,
                      size: 48,
                      isChecked: widget.store.isChecked(c.id),
                    ),
                    title: Text(c.name),
                    onChanged: (on) => setState(() => on! ? _picked.add(c.id) : _picked.remove(c.id)),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(16),
            child: ListenableBuilder(
              listenable: _name,
              builder: (_, _) => FilledButton(
                onPressed: _picked.isEmpty || _name.text.trim().isEmpty ? null : _make,
                child: Text(
                  _picked.isEmpty
                      ? 'Pick who is in it'
                      : _name.text.trim().isEmpty
                      ? 'Give it a name'
                      : 'Make group',
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

const _times = <(Duration?, String)>[
  (null, 'Off'),
  (Duration(minutes: 5), '5 minutes'),
  (Duration(hours: 1), '1 hour'),
  (Duration(days: 1), '1 day'),
  (Duration(days: 7), '1 week'),
];

/// About one person or group.
class InfoPage extends StatefulWidget {
  const InfoPage(this.store, this.chat, {super.key});
  final ChatStore store;
  final Chat chat;

  @override
  State<InfoPage> createState() => _InfoPageState();
}

class _InfoPageState extends State<InfoPage> {
  ChatStore get store => widget.store;
  Chat get chat => widget.chat;

  @override
  void initState() {
    super.initState();
    // The quantum lock starts without an event.
    store.refresh();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: store, builder: (context, _) => _page(context));

  Widget _page(BuildContext context) {
    final l = Look.of(context);
    final title = store.titleOf(chat);
    final group = store.groups[chat.group];
    final safety = store.contacts[chat.contact]?.safetyNumber?.replaceAll(RegExp(r'\s'), '');
    final hue = hueFor(seedOf(chat));
    final checked = store.isChecked(chat.contact);
    return Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom),
          children: [
            Center(
              child: PopIn(
                scale: .3,
                turn: -1,
                curve: bouncy,
                child: Avatar(
                  title,
                  picture: store.faceOf(chat.contact),
                  seed: seedOf(chat),
                  size: 168,
                  isGroup: chat.isGroup,
                  isChecked: checked,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 30, height: 1.15, fontWeight: FontWeight.w800),
            ),
            if (store.profileOf(chat.contact)?.bio case final bio? when bio.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 6, 32, 4),
                child: Text(bio, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18.5, height: 1.3)),
              ),
            if (store.profileOf(chat.contact)?.warnings.isNotEmpty ?? false)
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 6, 24, 6),
                child: Notice('Something in this text looks like a scam. Don’t open links or send money because of it.'),
              ),
            if (!chat.isGroup)
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 4, 32, 0),
                child: Text(
                  store.hasMoved(chat.contact)
                      ? 'Moved to another phone. Ask them if that was really them.'
                      : checked
                      ? 'Checked. You compared safety numbers.'
                      : 'Not checked yet. Compare the number below to give them petals.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: l.faint, fontSize: 16, height: 1.35),
                ),
              ),
            const SizedBox(height: 22),
            Section(null, [
              Builder(
                builder: (here) => ListTile(
                  leading: const Icon(Icons.perm_media_outlined),
                  title: const Text('Photos, voice, files and links'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(
                    GrowRoute<void>(
                      from: placeOf(here),
                      color: hue,
                      builder: (_) => Tinted(hue, child: SharedPage(store, chat)),
                    ),
                  ),
                ),
              ),
            ]),
            if (safety != null)
              Section('Safety number', [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  child: Column(
                    children: [
                      Text(
                        [for (var i = 0; i + 5 <= safety.length; i += 5) safety.substring(i, i + 5) + ((i ~/ 5) % 4 == 3 ? '\n' : '  ')]
                            .join()
                            .trim(),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 20,
                          height: 1.6,
                          fontWeight: FontWeight.w600,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '$title should see the same number. If not, someone is in the middle. Compare it in person or on a call.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: l.faint, fontSize: 15.5, height: 1.35),
                      ),
                      const SizedBox(height: 14),
                      if (checked)
                        TextButton(
                          onPressed: () => store.setChecked(chat.contact!, false),
                          child: Text('Mark as not checked', style: TextStyle(color: l.text, fontSize: 16)),
                        )
                      else
                        FilledButton(
                          style: FilledButton.styleFrom(backgroundColor: hue, foregroundColor: ink),
                          onPressed: () {
                            HapticFeedback.mediumImpact();
                            store.setChecked(chat.contact!, true);
                          },
                          child: const Text('We compared it, it matches'),
                        ),
                    ],
                  ),
                ),
              ]),
            if (store.contacts[chat.contact] case final c?)
              Section('Encryption', [
                ListTile(
                  leading: Icon(c.isQuantumSafe ? Icons.verified_user_outlined : Icons.hourglass_empty),
                  title: Text(c.isQuantumSafe ? 'Ready for quantum computers' : 'Quantum protection starts soon'),
                  subtitle: Text(
                    c.isQuantumSafe
                        ? 'What you send is also locked with ML-KEM-1024.'
                        : 'It turns on once your two phones have been in touch. Until then, messages have the usual encryption.',
                  ),
                ),
              ]),
            if (group != null)
              Section('${group.members.length + 1} people', [
                const ListTile(
                  leading: SizedBox(width: 42, child: Icon(Icons.person)),
                  title: Text('You'),
                ),
                for (final id in group.members)
                  ListTile(
                    leading: Avatar(store.nameOf(id), picture: store.faceOf(id), seed: id, size: 42, isChecked: store.isChecked(id)),
                    title: Text(store.nameOf(id)),
                  ),
                if (group.strangers > 0)
                  ListTile(
                    leading: Icon(Icons.info_outline, color: l.warn),
                    title: Text('${group.strangers} more you have not added. They can’t read what you send.'),
                  ),
              ]),
            Section('Disappearing messages', [
              for (final (time, name) in _times)
                ListTile(
                  title: Text(name),
                  trailing: chat.vanish == time ? Icon(Icons.check, color: Theme.of(context).colorScheme.primary) : null,
                  onTap: () => store.setVanish(chat, time),
                ),
            ]),
            Section(
              null,
              [
                SwitchListTile(
                  secondary: const Icon(Icons.push_pin_outlined),
                  title: const Text('Pin to the top'),
                  value: chat.isPinned,
                  onChanged: (on) => store.setPinned(chat, on),
                ),
                SwitchListTile(
                  secondary: const Icon(Icons.visibility_off_outlined),
                  title: const Text('Hide this chat'),
                  value: chat.isHidden,
                  onChanged: (on) {
                    if (on && !(store.status?.hasPin ?? false)) {
                      return toast(context, 'Set a PIN in settings first. It opens your hidden chats.');
                    }
                    store.setHidden(chat, on);
                    if (on) toast(context, 'Hidden. Pull your chat list down and hold to find it.');
                  },
                ),
              ],
              note: chat.isHidden
                  ? 'To find it, pull your chat list down and hold, then enter your PIN. You get no sign of new messages in it.'
                  : null,
            ),
            if (chat.isGroup || !store.isLinked)
              Section(null, [
                ListTile(
                  title: Text(chat.isGroup ? 'Leave group' : 'Remove $title', style: TextStyle(color: l.warn)),
                  onTap: () async {
                    final ok = await confirm(
                      context,
                      chat.isGroup ? 'Leave $title?' : 'Remove $title?',
                      'The chat is deleted from this phone.${chat.isGroup ? '' : ' To write again you have to swap codes again.'}',
                      chat.isGroup ? 'Leave' : 'Remove',
                    );
                    if (!ok || !context.mounted) return;
                    Navigator.of(context).popUntil((r) => r.isFirst);
                    await store.removeChat(chat);
                  },
                ),
              ]),
          ],
        ),
      ),
    );
  }
}

/// Something to be careful about.
class Notice extends StatelessWidget {
  const Notice(this.text, {super.key, this.action, this.onAction});
  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
    decoration: BoxDecoration(color: const Color(0xFFFFE3A8), borderRadius: BorderRadius.circular(22)),
    child: Row(
      spacing: 12,
      children: [
        const Icon(Icons.warning_amber_rounded, color: Color(0xFF5A3A00)),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(text, style: const TextStyle(fontSize: 16, height: 1.3, color: Color(0xFF3D2800))),
              if (action != null)
                Press(
                  onTap: onAction,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8, bottom: 4, right: 20),
                    child: Text(
                      action!,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Color(0xFF3D2800)),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// A titled group of rows on a raised card.
class Section extends StatelessWidget {
  const Section(this.title, this.children, {super.key, this.note});
  final String? title;
  final String? note;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(left: 14, bottom: 7),
              child: Text(
                title!,
                style: TextStyle(color: l.faint, fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
          Material(
            color: l.raised,
            borderRadius: BorderRadius.circular(28),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, c) in children.indexed) ...[if (i > 0) const Divider(indent: 16), c],
              ],
            ),
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 7, 14, 0),
              child: Text(note!, style: TextStyle(color: l.faint, fontSize: 15, height: 1.35)),
            ),
        ],
      ),
    );
  }
}
