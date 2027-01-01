import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'home.dart';
import 'look.dart';
import 'people.dart';
import 'store.dart';

/// A clock until it gets there, two ticks once it has, coloured once read.
class Ticks extends StatelessWidget {
  const Ticks(this.state, {super.key, required this.color, required this.seen, required this.failed});

  final MsgState state;
  final Color color, seen, failed;

  @override
  Widget build(BuildContext context) => switch (state) {
    MsgState.waiting => Icon(Icons.schedule, size: 14, color: color, semanticLabel: 'Waiting to be delivered'),
    MsgState.delivered => Icon(Icons.done_all, size: 16, color: color, semanticLabel: 'Delivered'),
    MsgState.read => Icon(Icons.done_all, size: 16, color: seen, semanticLabel: 'Read'),
    MsgState.failed => Icon(Icons.error_outline, size: 16, color: failed, semanticLabel: 'Not delivered'),
  };
}

class ChatPage extends StatefulWidget {
  const ChatPage(this.store, this.chat, {super.key});
  final ChatStore store;
  final Chat chat;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  Msg? _replyTo;
  Msg? _editing;
  bool _sending = false;

  ChatStore get s => widget.store;
  Chat get chat => widget.chat;

  @override
  void initState() {
    super.initState();
    s.open(chat);
  }

  @override
  void dispose() {
    s.close(chat);
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _guard(Future<void> Function() job) async {
    try {
      await job();
    } on MeshException catch (e) {
      if (!mounted) return;
      toast(context, switch (e.code) {
        'TooLong' => 'That is too long for one message.',
        'TooBig' => 'That file is too big. The limit is 16 MB.',
        'NoRelay' => 'Photos and files need the internet and a relay.',
        'UnknownMessage' => 'That message is too old to change.',
        _ => 'That did not work (${e.code}).',
      });
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    _sending = true;
    await _guard(() async {
      final e = _editing;
      e == null ? await s.send(chat, text, replyTo: _replyTo) : await s.edit(chat, e, text);
      _input.clear();
      if (mounted) setState(() => _replyTo = _editing = null);
    });
    _sending = false;
  }

  Future<void> _photo(ImageSource from) async {
    if (!s.isOnline) return toast(context, 'Photos need the internet. Text works over Bluetooth.');
    final XFile? x;
    try {
      // Re-encoding also drops the place and camera details from the photo.
      x = await ImagePicker().pickImage(source: from, maxWidth: 2048, maxHeight: 2048, imageQuality: 85, requestFullMetadata: false);
    } on PlatformException {
      if (mounted) toast(context, 'No access to photos. Allow it in your phone’s settings.');
      return;
    }
    if (x == null) return;
    final data = await x.readAsBytes();
    final mime = _pictureType(data);
    if (mime == null) {
      if (mounted) toast(context, 'That picture type is not supported yet.');
      return;
    }
    await _guard(() => s.sendFile(chat, data, 'photo.${mime.split('/').last}', mime));
  }

  void _attach() => showModalBottomSheet<void>(
    context: context,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: const Text('Photo'),
            onTap: () {
              Navigator.pop(sheet);
              _photo(ImageSource.gallery);
            },
          ),
          ListTile(
            leading: const Icon(Icons.photo_camera_outlined),
            title: const Text('Camera'),
            onTap: () {
              Navigator.pop(sheet);
              _photo(ImageSource.camera);
            },
          ),
        ],
      ),
    ),
  );

  void _reply(Msg m) {
    setState(() {
      _replyTo = m;
      _editing = null;
    });
    _focus.requestFocus();
  }

  void _menu(Msg m) {
    if (m.deleted) return;
    HapticFeedback.mediumImpact();
    final l = Look.of(context);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) {
        void then(void Function() job) {
          Navigator.pop(sheet);
          job();
        }

        Widget item(IconData icon, String text, void Function() job, {bool red = false}) => ListTile(
          leading: Icon(icon, color: red ? l.warn : null),
          title: Text(text, style: TextStyle(color: red ? l.warn : null)),
          onTap: () => then(job),
        );
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 14, 12, 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      for (final e in const ['👍', '❤️', '😂', '😮', '😢', '🙏'])
                        InkResponse(
                          onTap: () => then(() => _guard(() => s.react(chat, m, e))),
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(shape: BoxShape.circle, color: m.reactions[0] == e ? l.line : null),
                            child: Text(e, style: const TextStyle(fontSize: 28)),
                          ),
                        ),
                    ],
                  ),
                ),
                const Divider(),
                item(Icons.reply, 'Reply', () => _reply(m)),
                if (m.text.isNotEmpty)
                  item(Icons.copy, 'Copy', () => Clipboard.setData(ClipboardData(text: m.text))),
                if (m.isMine && m.file == null)
                  item(Icons.edit_outlined, 'Edit', () {
                    setState(() {
                      _editing = m;
                      _replyTo = null;
                      _input.text = m.text;
                    });
                    _focus.requestFocus();
                  }),
                item(
                  Icons.delete_outline,
                  'Delete for me',
                  () => _guard(() => s.delete(chat, m, everywhere: false)),
                  red: true,
                ),
                if (m.isMine)
                  item(
                    Icons.delete_forever_outlined,
                    'Delete for everyone',
                    () => _guard(() => s.delete(chat, m, everywhere: true)),
                    red: true,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: s, builder: (context, _) => _page(context));

  Widget _page(BuildContext context) {
    final l = Look.of(context);
    final title = s.titleOf(chat);
    final all = chat.messages;
    final now = DateTime.now();
    final near = !chat.isGroup && s.isNearby(chat.contact!);
    final under = chat.isGroup
        ? '${(s.groups[chat.group]?.members.length ?? 0) + 1} people'
        : near
        ? 'Nearby, over Bluetooth'
        : 'End-to-end encrypted';
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        shape: Border(bottom: BorderSide(color: l.line, width: 0.7)),
        title: InkWell(
          onTap: () =>
              Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => InfoPage(s, chat))),
          child: Row(
            spacing: 10,
            children: [
              Avatar(title, size: 38, isGroup: chat.isGroup, isNearby: near),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                    Text(under, style: TextStyle(fontSize: 12.5, color: near ? Theme.of(context).colorScheme.primary : l.faint)),
                  ],
                ),
              ),
            ],
          ),
        ),
        actions: [
          if (chat.vanish != null)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Icon(Icons.timer_outlined, size: 20, color: l.faint, semanticLabel: 'Disappearing messages are on'),
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: all.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text(
                          'Only the people in this chat can read it.\nText works even without internet.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: l.faint, height: 1.5),
                        ),
                      ),
                    )
                  : ListView.builder(
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
                      itemCount: all.length,
                      itemBuilder: (context, back) {
                        final i = all.length - 1 - back;
                        final m = all[i];
                        bool joins(int j) =>
                            j >= 0 &&
                            j < all.length &&
                            all[j].from == m.from &&
                            dayName(all[j].at, now) == dayName(m.at, now) &&
                            all[j].at.difference(m.at).inMinutes.abs() < 5;
                        final newDay = i == 0 || dayName(all[i - 1].at, now) != dayName(m.at, now);
                        return Column(
                          key: ValueKey('${m.from}/${m.id}'),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (newDay) _Day(dayName(m.at, now)),
                            Dismissible(
                              key: ValueKey(m),
                              direction: m.deleted ? DismissDirection.none : DismissDirection.startToEnd,
                              dismissThresholds: const {DismissDirection.startToEnd: 0.15},
                              confirmDismiss: (_) async {
                                _reply(m);
                                return false;
                              },
                              background: Align(
                                alignment: Alignment.centerLeft,
                                child: Icon(Icons.reply, color: l.faint),
                              ),
                              child: _Bubble(
                                store: s,
                                chat: chat,
                                m: m,
                                isFirst: !joins(i - 1),
                                isLast: !joins(i + 1),
                                onMenu: () => _menu(m),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
            ),
            if (_replyTo ?? _editing case final m?)
              _Quote(
                title: _editing != null ? 'Edit message' : 'Reply to ${s.nameOf(m.from)}',
                text: shortText(m),
                onClose: () => setState(() {
                  if (_editing != null) _input.clear();
                  _replyTo = _editing = null;
                }),
              ),
            _Composer(input: _input, focus: _focus, onSend: _send, onAttach: _attach),
          ],
        ),
      ),
    );
  }
}

/// The real type, from the first bytes, so that it always matches the name.
String? _pictureType(Uint8List d) {
  bool starts(List<int> b) => d.length > b.length && List.generate(b.length, (i) => d[i] == b[i]).every((x) => x);
  if (starts([0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (starts([0x89, 0x50, 0x4E, 0x47])) return 'image/png';
  if (starts([0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  return null;
}

class _Day extends StatelessWidget {
  const _Day(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Center(
      child: Text(text, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: Look.of(context).faint)),
    ),
  );
}

class _Quote extends StatelessWidget {
  const _Quote({required this.title, required this.text, required this.onClose});
  final String title, text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.only(left: 16),
    decoration: BoxDecoration(border: Border(top: BorderSide(color: Look.of(context).line))),
    child: Row(
      children: [
        Container(width: 3, height: 34, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.primary)),
              Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: Look.of(context).faint)),
            ],
          ),
        ),
        IconButton(tooltip: 'Cancel', icon: const Icon(Icons.close), onPressed: onClose),
      ],
    ),
  );
}

class _Composer extends StatelessWidget {
  const _Composer({required this.input, required this.focus, required this.onSend, required this.onAttach});
  final TextEditingController input;
  final FocusNode focus;
  final VoidCallback onSend, onAttach;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 6, 8, 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        IconButton(tooltip: 'Attach', icon: const Icon(Icons.add), iconSize: 28, onPressed: onAttach),
        Expanded(
          child: TextField(
            controller: input,
            focusNode: focus,
            minLines: 1,
            maxLines: 6,
            textCapitalization: TextCapitalization.sentences,
            // Keyboards may otherwise learn from private messages.
            enableIMEPersonalizedLearning: false,
            decoration: InputDecoration(
              hintText: 'Message',
              isDense: true,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide.none),
            ),
          ),
        ),
        const SizedBox(width: 8),
        ListenableBuilder(
          listenable: input,
          builder: (context, _) => IconButton.filled(
            tooltip: 'Send',
            icon: const Icon(Icons.arrow_upward),
            onPressed: input.text.trim().isEmpty ? null : onSend,
          ),
        ),
      ],
    ),
  );
}

/// A rounded box whose lower corner points at the writer.
class _Shape extends CustomPainter {
  _Shape(this.color, {required this.isMine, required this.hasTail});
  final Color color;
  final bool isMine, hasTail;

  @override
  void paint(Canvas canvas, Size size) {
    if (isMine) {
      canvas
        ..translate(size.width, 0)
        ..scale(-1, 1);
    }
    final w = size.width, h = size.height;
    const r = 18.0, t = 6.0;
    final p = Path()..addRRect(RRect.fromLTRBR(t, 0, w - t, h, const Radius.circular(r)));
    if (hasTail) {
      final tail = Path()
        ..moveTo(t, h - 18)
        ..quadraticBezierTo(t, h - 4, 0, h)
        ..quadraticBezierTo(t + 7, h + 1, t + 13, h - 5)
        ..close();
      canvas.drawPath(Path.combine(PathOperation.union, p, tail), Paint()..color = color);
    } else {
      canvas.drawPath(p, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_Shape o) => o.color != color || o.hasTail != hasTail || o.isMine != isMine;
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.store,
    required this.chat,
    required this.m,
    required this.isFirst,
    required this.isLast,
    required this.onMenu,
  });

  final ChatStore store;
  final Chat chat;
  final Msg m;
  final bool isFirst, isLast;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final mine = m.isMine;
    final ink = mine ? l.onMine : l.onTheirs;
    final soft = mine ? l.onMine.withValues(alpha: .75) : l.faint;
    final file = m.deleted ? null : m.file;
    final replied = m.replyTo == null ? null : chat.find(m.replyTo!);
    final onlyEmoji = file == null && !m.deleted && m.replyTo == null && _isEmoji(m.text);

    final meta = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 3,
      children: [
        if (m.goesAt != null || m.vanish != null) Icon(Icons.timer_outlined, size: 12, color: onlyEmoji ? l.faint : soft),
        Text(
          '${m.edited && !m.deleted ? 'edited ' : ''}${clock(context, m.at)}',
          textScaler: TextScaler.noScaling,
          style: TextStyle(fontSize: 11, color: onlyEmoji ? l.faint : soft),
        ),
        if (mine && !m.deleted)
          Ticks(
            store.stateOf(chat, m),
            color: onlyEmoji ? l.faint : soft,
            seen: onlyEmoji ? Theme.of(context).colorScheme.primary : l.seen,
            failed: onlyEmoji ? l.warn : const Color(0xFFFFC2BC),
          ),
      ],
    );

    Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (chat.isGroup && !mine && isFirst)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              store.nameOf(m.from),
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: Color.lerp(tintFor(store.nameOf(m.from)), ink, Theme.of(context).brightness == Brightness.dark ? .5 : 0),
              ),
            ),
          ),
        if (m.replyTo != null && !m.deleted)
          Container(
            margin: const EdgeInsets.only(bottom: 5, top: 2),
            padding: const EdgeInsets.fromLTRB(9, 5, 10, 6),
            decoration: BoxDecoration(
              color: ink.withValues(alpha: .1),
              borderRadius: BorderRadius.circular(9),
              border: Border(left: BorderSide(color: ink.withValues(alpha: .6), width: 3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (replied != null)
                  Text(store.nameOf(replied.from), style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: ink)),
                Text(
                  replied == null ? 'Earlier message' : shortText(replied),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13.5, color: soft),
                ),
              ],
            ),
          ),
        if (file != null)
          file.isImage ? _Photo(store, file) : _FileRow(file, ink: ink, soft: soft),
        if (m.warnings.isNotEmpty && !m.deleted) _Warning(m.warnings),
        Stack(
          children: [
            Padding(
              padding: EdgeInsets.only(bottom: m.text.isEmpty && !m.deleted ? 16 : 0),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: m.deleted ? 'Message deleted' : m.text,
                      style: TextStyle(
                        fontSize: onlyEmoji ? 44 : 16,
                        height: onlyEmoji ? 1.2 : 1.3,
                        color: m.deleted ? soft : ink,
                        fontStyle: m.deleted ? FontStyle.italic : null,
                      ),
                    ),
                    // Keeps the last line clear of the time.
                    WidgetSpan(child: Visibility.maintain(visible: false, child: Padding(padding: const EdgeInsets.only(left: 10), child: meta))),
                  ],
                ),
              ),
            ),
            Positioned(right: 0, bottom: 0, child: ExcludeSemantics(excluding: false, child: meta)),
          ],
        ),
      ],
    );

    body = Padding(
      padding: EdgeInsets.fromLTRB(mine ? 13 : 18, 7, mine ? 18 : 13, 7),
      child: body,
    );
    if (!onlyEmoji) {
      body = CustomPaint(
        painter: _Shape(mine ? l.mine : l.theirs, isMine: mine, hasTail: isLast),
        child: body,
      );
    }

    final counts = <String, int>{};
    for (final e in m.reactions.values) {
      counts[e] = (counts[e] ?? 0) + 1;
    }
    return Padding(
      padding: EdgeInsets.only(top: isFirst ? 7 : 2, bottom: counts.isEmpty ? 0 : 16),
      child: Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .8),
          child: GestureDetector(
            onLongPress: onMenu,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                body,
                if (counts.isNotEmpty)
                  Positioned(
                    bottom: -15,
                    right: mine ? 18 : null,
                    left: mine ? null : 18,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: l.raised,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: l.page, width: 2),
                      ),
                      child: Text(
                        [for (final c in counts.entries) '${c.key}${c.value > 1 ? ' ${c.value}' : ''}'].join(' '),
                        style: TextStyle(fontSize: 13, color: l.onTheirs),
                      ),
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

/// One to three emoji and nothing else are shown large.
bool _isEmoji(String t) =>
    t.isNotEmpty &&
    t.characters.length <= 3 &&
    t.characters.every((c) => c.runes.first >= 0x1F000 || (c.runes.first >= 0x2600 && c.runes.first <= 0x27BF));

class _Photo extends StatelessWidget {
  const _Photo(this.store, this.file);
  final ChatStore store;
  final Attachment file;

  @override
  Widget build(BuildContext context) {
    Widget box(Widget child) => Container(
      width: 240,
      height: 180,
      alignment: Alignment.center,
      color: Colors.black.withValues(alpha: .12),
      child: child,
    );
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 5),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: file.stored == null
            ? box(const Text('Photo on its way'))
            : FutureBuilder(
                future: store.file(file.stored!),
                builder: (context, r) => r.connectionState != ConnectionState.done
                    ? box(const SizedBox.shrink())
                    : r.data == null
                    ? box(const Text('Photo not available'))
                    : GestureDetector(
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            fullscreenDialog: true,
                            builder: (_) => Scaffold(
                              backgroundColor: Colors.black,
                              appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
                              body: Center(child: InteractiveViewer(maxScale: 6, child: Image.memory(r.data!))),
                            ),
                          ),
                        ),
                        child: Image.memory(
                          r.data!,
                          width: 240,
                          height: 180,
                          cacheWidth: 720,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                          semanticLabel: 'Photo',
                          errorBuilder: (_, _, _) => box(const Text('Photo could not be shown')),
                        ),
                      ),
              ),
      ),
    );
  }
}

class _FileRow extends StatelessWidget {
  const _FileRow(this.file, {required this.ink, required this.soft});
  final Attachment file;
  final Color ink, soft;

  @override
  Widget build(BuildContext context) {
    final size = file.size < 1 << 20 ? '${(file.size / 1024).ceil()} KB' : '${(file.size / (1 << 20)).toStringAsFixed(1)} MB';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 10,
        children: [
          Icon(Icons.insert_drive_file_outlined, color: ink, size: 32),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(file.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(color: ink, fontWeight: FontWeight.w600)),
                Text(file.stored == null ? '$size, on its way' : size, style: TextStyle(color: soft, fontSize: 12.5)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Warning extends StatelessWidget {
  const _Warning(this.warnings);

  /// As the library gives them: `Danger: LookalikeLetters (paypa1.com)`.
  final List<String> warnings;

  static String _plain(String w) => switch (RegExp(r': (\w+) ').firstMatch(w)?.group(1)) {
    'HiddenUser' || 'NamesABrandItIsNot' || 'LookalikeLetters' => 'This link pretends to be another site',
    'RunsCode' || 'DownloadsAProgram' => 'This link can install or run something',
    'BareAddress' || 'ShortenedLink' || 'FreeHosting' => 'You can’t tell who runs this link',
    'Program' || 'ArchiveWithProgram' => 'This file is a program',
    'DisguisedName' || 'NotWhatItClaims' => 'This file is not what its name says',
    'LockedArchive' => 'This file is locked, so it could not be checked',
    'Macros' || 'ActivePdf' || 'WebPage' => 'This file can run code when opened',
    _ => 'Something about this looks wrong',
  };

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 3, bottom: 6),
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
    decoration: BoxDecoration(color: const Color(0xFFFFE3A8), borderRadius: BorderRadius.circular(9)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 7,
      children: [
        const Icon(Icons.warning_amber_rounded, size: 18, color: Color(0xFF5A3A00)),
        Flexible(
          child: Text(
            '${{for (final w in warnings) _plain(w)}.join('. ')}. Ask before you open it.',
            style: const TextStyle(fontSize: 13, color: Color(0xFF3D2800)),
          ),
        ),
      ],
    ),
  );
}
