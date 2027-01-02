import 'dart:math' as math;
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'home.dart';
import 'look.dart';
import 'media.dart';
import 'menu.dart';
import 'motion.dart';
import 'people.dart';
import 'phone.dart';
import 'store.dart';

/// A clock at first, one tick once the relay has it, two once their phone
/// does, and an eye once read.
class Ticks extends StatelessWidget {
  const Ticks(this.state, {super.key, required this.color, required this.failed});

  final MsgState state;
  final Color color, failed;

  @override
  Widget build(BuildContext context) {
    final (icon, size, label) = switch (state) {
      MsgState.waiting => (Icons.schedule, 15.0, 'Waiting to be delivered'),
      MsgState.sent => (Icons.done, 16.0, 'Sent'),
      MsgState.delivered => (Icons.done_all, 17.0, 'Delivered'),
      MsgState.read => (Icons.visibility, 16.0, 'Read'),
      MsgState.failed => (Icons.error_outline, 17.0, 'Not delivered'),
    };
    return PopIn(
      key: ValueKey(state),
      isOn: state != MsgState.waiting,
      from: Offset.zero,
      scale: 0,
      curve: bouncy,
      child: Icon(icon, size: size, color: state == MsgState.failed ? failed : color, semanticLabel: label),
    );
  }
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

  /// The message whose path is shown.
  Msg? _opened;

  /// What has been on the screen. Only newer messages spring in.
  late final Set<Msg> _known = {...chat.messages};

  /// The list as drawn, with messages that are just popping away.
  late List<Msg> _shown = [...chat.messages];
  final _going = <Msg>{};
  Timer? _clear;

  ChatStore get s => widget.store;
  Chat get chat => widget.chat;

  @override
  void initState() {
    super.initState();
    s
      ..open(chat)
      ..addListener(_follow);
  }

  @override
  void dispose() {
    s
      ..removeListener(_follow)
      ..close(chat);
    _clear?.cancel();
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Keeps what has just gone for a moment, so that it can be seen to go.
  void _follow() {
    final now = chat.messages;
    final next = [...now];
    if (!isCalm(context)) {
      for (final (i, m) in _shown.indexed) {
        if (now.contains(m)) continue;
        if (!_going.contains(m)) {
          // A locked or emptied chat must not linger.
          if (now.isEmpty && _shown.length > 1) continue;
          _going.add(m);
          _clear?.cancel();
          _clear = Timer(const Duration(milliseconds: 380), () {
            if (!mounted) return;
            setState(() {
              _going.clear();
              _shown = [...chat.messages];
            });
          });
        }
        next.insert(i.clamp(0, next.length), m);
      }
    }
    _shown = next;
  }

  Future<void> _guard(Future<void> Function() job) async {
    try {
      await job();
    } on MeshException catch (e) {
      if (!mounted) return;
      toast(context, switch (e.code) {
        'TooLong' => 'That is too long for one message.',
        'TooBig' => 'That file is too big. The limit is 16 MB.',
        'NoRelay' => 'Photos and files need the internet and a server.',
        'UnknownMessage' => 'That message is too old to change.',
        _ => 'That did not work (${e.code}).',
      });
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    _sending = true;
    HapticFeedback.lightImpact();
    await _guard(() async {
      final e = _editing;
      e == null ? await s.send(chat, text, replyTo: _replyTo) : await s.edit(chat, e, text);
      _input.clear();
      if (mounted) setState(() => _replyTo = _editing = null);
    });
    _sending = false;
  }

  /// Runs something that opens another app, which should not lock this one.
  Future<T?> _away<T>(Future<T> Function() job, String refused) async {
    s.isPicking = true;
    try {
      return await job();
    } on FileTooBig {
      if (mounted) toast(context, 'That file is too big. The limit is 16 MB.');
    } on PlatformException {
      if (mounted) toast(context, refused);
    } finally {
      s.isPicking = false;
    }
    return null;
  }

  bool _canSend(String what) {
    if (s.isOnline) return true;
    toast(context, '$what need the internet. Text works over Bluetooth.');
    return false;
  }

  Future<void> _photos(Future<List<Uint8List>> Function() pick) async {
    if (!_canSend('Photos')) return;
    final all = await _away(pick, 'No access to photos. Allow it in your phone’s settings.') ?? [];
    for (final data in all) {
      final mime = _pictureType(data);
      if (mime == null) {
        if (mounted) toast(context, 'That picture type is not supported yet.');
        continue;
      }
      await _guard(() => s.sendFile(chat, data, 'photo.${mime.split('/').last}', mime));
    }
  }

  Future<void> _file() async {
    if (!_canSend('Files')) return;
    final f = await _away(Phone.on.pickFile, 'That file could not be opened.');
    if (f == null || !mounted) return;
    if (f.data.isEmpty) return toast(context, 'That file is empty.');
    await _guard(() => s.sendFile(chat, f.data, f.name, f.mime));
  }

  Future<void> _voice() async {
    if (!_canSend('Voice notes')) return;
    _focus.unfocus();
    await Player.one.stop();
    final r = await _away(Phone.on.record, 'The microphone is not available.');
    if (!mounted) return r?.cancel();
    if (r == null) return toast(context, 'No access to the microphone. Allow it in your phone’s settings.');
    final hue = hueFor(seedOf(chat));
    final note = await Navigator.of(context).push<VoiceNote>(
      GrowRoute<VoiceNote>(
        color: hue,
        builder: (_) => Tinted(hue, child: RecordPage(r, hue: hue)),
      ),
    );
    if (note != null) await _guard(() => s.sendFile(chat, note.data, note.name, 'audio/mp4'));
  }

  void _attach() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      left: false,
      right: false,
      minimum: const EdgeInsets.fromLTRB(16, 24, 16, 20),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceAround,
              children: [
                for (final (icon, hue, name, job) in [
                  (Icons.photo_library_outlined, hues[0], 'Photos', () => _photos(Phone.on.pickPhotos)),
                  (Icons.photo_camera_outlined, hues[2], 'Camera', () => _photos(() async => [?await Phone.on.takePhoto()])),
                  (Icons.insert_drive_file_outlined, hues[3], 'File', _file),
                ])
                  Press(
                    onTap: () {
                      Navigator.pop(sheet);
                      job();
                    },
                    child: Column(
                      spacing: 7,
                      children: [
                        Morph(
                          const Petal(6, .1),
                          color: hue,
                          size: 74,
                          child: Icon(icon, color: ink, size: 34),
                        ),
                        Text(name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            Text(
              'Photos lose their place and camera details before they go. Files go as they are.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15, height: 1.35, color: Look.of(sheet).faint),
            ),
          ],
        ),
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

  /// The message that the menu is showing, which is hidden in the list meanwhile.
  Msg? _lifted;

  Future<void> _menu(BuildContext from, Msg m, Widget copy) async {
    if (m.deleted || _lifted != null) return;
    HapticFeedback.mediumImpact();
    // A keyboard that closes underneath would move everything.
    _focus.unfocus();
    final place = placeOf(from)();
    if (place == null) return;
    final box = context.findRenderObject()! as RenderBox;
    setState(() => _lifted = m);
    final job = await Navigator.of(context).push(
      MessageMenu(
        place: place.shift(-box.localToGlobal(Offset.zero)),
        bubble: InheritedTheme.captureAll(context, Material(type: MaterialType.transparency, child: copy)),
        theme: Theme.of(context),
        isMine: m.isMine,
        hue: hueFor(seedOf(chat)),
        mine: m.reactions[0],
        onReact: (e) => _guard(() => s.react(chat, m, e)),
        items: [
          MenuItem(Icons.reply, 'Reply', () => _reply(m)),
          if (m.text.isNotEmpty) MenuItem(Icons.copy, 'Copy', () => Clipboard.setData(ClipboardData(text: m.text))),
          if (m.isMine && m.file == null)
            MenuItem(Icons.edit_outlined, 'Edit', () {
              setState(() {
                _editing = m;
                _replyTo = null;
                _input.text = m.text;
              });
              _focus.requestFocus();
            }),
          MenuItem(Icons.delete_outline, 'Delete for me', () => _guard(() => s.delete(chat, m, everywhere: false)), isRed: true),
          if (m.isMine)
            MenuItem(
              Icons.delete_forever_outlined,
              'Delete for everyone',
              () => _guard(() => s.delete(chat, m, everywhere: true)),
              isRed: true,
            ),
        ],
      ),
    );
    if (!mounted) return;
    setState(() => _lifted = null);
    job?.call();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: s, builder: (context, _) => _page(context));

  Widget _page(BuildContext context) {
    final l = Look.of(context);
    final title = s.titleOf(chat);
    final hue = hueFor(seedOf(chat));
    final all = _shown;
    final now = DateTime.now();
    final near = !chat.isGroup && s.isNearby(chat.contact!);
    final newestMine = chat.messages.lastOrNull?.isMine ?? false ? chat.messages.last : null;
    final under = chat.isGroup
        ? '${(s.groups[chat.group]?.members.length ?? 0) + 1} people'
        : near
        ? 'In range, over Bluetooth'
        : s.isOnline
        ? 'Over the internet'
        : 'Out of range';
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 66,
        titleSpacing: 0,
        title: Builder(
          builder: (here) => Press(
            label: '$title, $under. About this chat',
            onTap: () => Navigator.of(context).push(
              GrowRoute<void>(
                from: placeOf(here),
                shape: shapeOf(s, chat),
                color: hue,
                builder: (_) => Tinted(hue, child: InfoPage(s, chat)),
              ),
            ),
            child: Row(
              spacing: 11,
              children: [
                Avatar(
                  title,
                  picture: s.faceOf(chat.contact),
                  seed: seedOf(chat),
                  size: 46,
                  isGroup: chat.isGroup,
                  isChecked: s.isChecked(chat.contact),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 20, height: 1.2, fontWeight: FontWeight.w700),
                      ),
                      Text(
                        under,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, height: 1.25, fontWeight: FontWeight.w400, color: l.faint),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          if (chat.vanish != null)
            Padding(
              padding: const EdgeInsets.only(left: 8, right: 18),
              child: Icon(Icons.timer_outlined, size: 22, color: l.text, semanticLabel: 'Disappearing messages are on'),
            )
          else
            const SizedBox(width: 12),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (s.hasMoved(chat.contact))
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                child: Notice(
                  '$title moved to another phone with a recovery key. Ask in person or on a call if it was really them. '
                  'The safety number can’t tell you.',
                  action: 'It was them',
                  onAction: () => s.trustMove(chat.contact!),
                ),
              )
            else if (s.twinOf(chat.contact) != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
                child: Notice(
                  'This is another $title, with a different key from the one you had. Compare safety numbers before you trust it.',
                  action: 'Compare',
                  onAction: () => Navigator.of(context).push(
                    GrowRoute<void>(
                      color: hue,
                      builder: (_) => Tinted(hue, child: InfoPage(s, chat)),
                    ),
                  ),
                ),
              ),
            Expanded(
              child: all.isEmpty
                  ? Center(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(32),
                        child: Column(
                          children: [
                            PopIn(
                              scale: 0,
                              turn: -2,
                              curve: bouncy,
                              child: Avatar(
                                title,
                                picture: s.faceOf(chat.contact),
                                seed: seedOf(chat),
                                size: 130,
                                isGroup: chat.isGroup,
                                isChecked: s.isChecked(chat.contact),
                              ),
                            ),
                            const SizedBox(height: 22),
                            Text(
                              'Only the people in this chat can read it.\nText works even without internet.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: l.faint, fontSize: 16, height: 1.45),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.builder(
                      reverse: true,
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                      itemCount: all.length,
                      // Keeps photos and running motion when a message comes in.
                      findChildIndexCallback: (key) {
                        final i = all.indexWhere((m) => ObjectKey(m) == key);
                        return i < 0 ? null : all.length - 1 - i;
                      },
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
                          key: ObjectKey(m),
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (newDay) _Day(dayName(m.at, now)),
                            _Going(
                              isGoing: _going.contains(m),
                              align: m.isMine ? Alignment.centerRight : Alignment.centerLeft,
                              child: PopIn(
                                isOn: _known.add(m),
                                from: m.isMine ? const Offset(-30, 70) : const Offset(-20, 24),
                                scale: m.isMine ? .7 : .3,
                                turn: m.isMine ? .05 : -.14,
                                align: m.isMine ? Alignment.bottomRight : Alignment.bottomLeft,
                                curve: m.isMine ? soft : bouncy,
                                child: Dismissible(
                                  key: ValueKey(m),
                                  direction: m.deleted ? DismissDirection.none : DismissDirection.startToEnd,
                                  dismissThresholds: const {DismissDirection.startToEnd: 0.15},
                                  confirmDismiss: (_) async {
                                    HapticFeedback.lightImpact();
                                    _reply(m);
                                    return false;
                                  },
                                  background: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Icon(Icons.reply, color: l.text),
                                  ),
                                  child: Builder(
                                    builder: (here) {
                                      _Bubble bubble([VoidCallback? onTap, VoidCallback? onMenu]) => _Bubble(
                                        store: s,
                                        chat: chat,
                                        m: m,
                                        hue: hue,
                                        isFirst: !joins(i - 1),
                                        isLast: !joins(i + 1),
                                        onTap: onTap,
                                        onMenu: onMenu,
                                        onReply: () => _reply(m),
                                      );
                                      return Visibility.maintain(
                                        visible: _lifted != m,
                                        child: bubble(
                                          () => setState(() => _opened = _opened == m ? null : m),
                                          () => _menu(here, m, bubble()),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ),
                            AnimatedSize(
                              duration: ms(context, 320),
                              curve: Curves.easeOutCubic,
                              alignment: m.isMine ? Alignment.topRight : Alignment.topLeft,
                              child: _opened == m
                                  ? _Under(_pathOf(s, chat, m), isMine: m.isMine)
                                  : m == newestMine && !m.deleted
                                  ? _Under(_stateText(s, chat, m), isMine: true)
                                  : const SizedBox(width: double.infinity),
                            ),
                          ],
                        );
                      },
                    ),
            ),
            AnimatedSize(
              duration: ms(context, 260),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              child: switch (_replyTo ?? _editing) {
                final m? => _Quote(
                  hue: hue,
                  title: _editing != null ? 'Edit message' : 'Reply to ${s.nameOf(m.from)}',
                  text: shortText(m),
                  onClose: () => setState(() {
                    if (_editing != null) _input.clear();
                    _replyTo = _editing = null;
                  }),
                ),
                null => const SizedBox(width: double.infinity),
              },
            ),
            _Composer(input: _input, focus: _focus, hue: hue, onSend: _send, onAttach: _attach, onVoice: _voice),
          ],
        ),
      ),
    );
  }
}

/// Where one's newest message is, in a word.
String _stateText(ChatStore s, Chat c, Msg m) => switch (s.stateOf(c, m)) {
  MsgState.read => 'Read',
  MsgState.sent => 'Sent',
  MsgState.delivered => 'Delivered',
  MsgState.failed => 'Not delivered',
  MsgState.waiting =>
    s.isOnline || (c.isGroup ? s.groups[c.group]?.members.any(s.isNearby) ?? false : s.isNearby(c.contact!))
        ? 'On its way'
        : 'Waiting for range or internet',
};

/// How a message travelled. Phones hide how many passed it on, so that the
/// sender can't be found, and so there is no number here.
String _pathOf(ChatStore s, Chat c, Msg m) {
  if (!m.isMine) {
    return switch (m.via) {
      MeshVia.bluetooth => 'Came over Bluetooth, straight from them or through other phones. Those could not read it.',
      MeshVia.internet => 'Came over the internet, through a server that could not read it.',
      null => 'How this one travelled was not saved.',
    };
  }
  final state = s.stateOf(c, m);
  if (state == MsgState.failed) return 'It did not get there in time. Send it again.';
  if (state == MsgState.waiting || state == MsgState.sent) {
    final have = c.isGroup && m.delivered.isNotEmpty ? '${m.delivered.length} of ${s.groups[c.group]?.members.length} have it. ' : '';
    if (state == MsgState.sent) {
      return '${have}It is sealed and waiting at the server, which can\'t read it. It gets there when their phone is online.';
    }
    return '${have}It goes when they come into Bluetooth range, or over the internet when that works.';
  }
  final word = state == MsgState.read ? 'Read' : 'Delivered';
  return switch (m.via) {
    MeshVia.bluetooth => '$word. Their receipt came over Bluetooth, straight or through other phones.',
    MeshVia.internet => '$word. Their receipt came over the internet, through the server.',
    null => '$word. How it travelled was not saved.',
  };
}

class _Under extends StatelessWidget {
  const _Under(this.text, {required this.isMine});
  final String text;
  final bool isMine;

  @override
  Widget build(BuildContext context) => Align(
    alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
    child: Container(
      constraints: const BoxConstraints(maxWidth: 300),
      padding: const EdgeInsets.fromLTRB(10, 5, 10, 4),
      child: Text(
        text,
        textAlign: isMine ? TextAlign.right : TextAlign.left,
        style: TextStyle(fontSize: 14, height: 1.3, color: Look.of(context).faint),
      ),
    ),
  );
}

/// Swells and pops when its message has gone.
class _Going extends StatelessWidget {
  const _Going({required this.isGoing, required this.align, required this.child});
  final bool isGoing;
  final Alignment align;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder(
    tween: Tween(begin: 0.0, end: isGoing ? 1.0 : 0.0),
    duration: ms(context, 360),
    child: IgnorePointer(ignoring: isGoing, child: child),
    builder: (_, t, child) => ClipRect(
      clipBehavior: t > .5 ? Clip.hardEdge : Clip.none,
      child: Align(
        heightFactor: 1 - Curves.easeInOut.transform(((t - .5) * 2).clamp(0, 1)),
        child: Transform.scale(
          alignment: align,
          scale: t < .35 ? 1 + t * .25 : (1.0875 * (1 - (t - .35) / .5)).clamp(0, 2),
          child: Opacity(opacity: (1 - (t - .35) * 2).clamp(0, 1), child: child),
        ),
      ),
    ),
  );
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
      child: Text(
        text,
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Look.of(context).faint),
      ),
    ),
  );
}

class _Quote extends StatelessWidget {
  const _Quote({required this.hue, required this.title, required this.text, required this.onClose});
  final Color hue;
  final String title, text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 6, 6, 0),
    child: Row(
      children: [
        Morph(const Petal(5, .12), color: hue, size: 26),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
              Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15, color: Look.of(context).faint),
              ),
            ],
          ),
        ),
        IconButton(tooltip: 'Cancel', icon: const Icon(Icons.close), onPressed: onClose),
      ],
    ),
  );
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.input,
    required this.focus,
    required this.hue,
    required this.onSend,
    required this.onAttach,
    required this.onVoice,
  });
  final TextEditingController input;
  final FocusNode focus;
  final Color hue;
  final VoidCallback onSend, onAttach, onVoice;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      spacing: 8,
      children: [
        RoundButton(Icons.add, tooltip: 'Attach', size: 52, onTap: onAttach),
        Expanded(
          child: TextField(
            controller: input,
            focusNode: focus,
            minLines: 1,
            maxLines: 6,
            style: const TextStyle(fontSize: 17),
            textCapitalization: TextCapitalization.sentences,
            // Keyboards may otherwise learn from private messages.
            enableIMEPersonalizedLearning: false,
            decoration: const InputDecoration(hintText: 'Message', hintMaxLines: 1),
          ),
        ),
        ListenableBuilder(
          listenable: input,
          builder: (context, _) {
            final ready = input.text.trim().isNotEmpty;
            return Press(
              tooltip: ready ? 'Send' : 'Voice note',
              onTap: ready ? onSend : onVoice,
              child: Morph(
                ready ? const Petal(6, .1) : const Petal(5, .12),
                color: hue,
                size: 52,
                child: Icon(ready ? Icons.arrow_upward : Icons.mic, size: 26, color: ink),
              ),
            );
          },
        ),
      ],
    ),
  );
}

class _Bubble extends StatefulWidget {
  const _Bubble({
    required this.store,
    required this.chat,
    required this.m,
    required this.hue,
    required this.isFirst,
    required this.isLast,
    required this.onTap,
    required this.onMenu,
    this.onReply,
  });

  final ChatStore store;
  final Chat chat;
  final Msg m;
  final Color hue;
  final bool isFirst, isLast;
  final VoidCallback? onTap, onMenu, onReply;

  @override
  State<_Bubble> createState() => _BubbleState();
}

class _BubbleState extends State<_Bubble> {
  ChatStore get store => widget.store;
  Chat get chat => widget.chat;
  Msg get m => widget.m;
  Color get hue => widget.hue;
  bool get isFirst => widget.isFirst;
  bool get isLast => widget.isLast;
  VoidCallback? get onTap => widget.onTap;
  VoidCallback? get onMenu => widget.onMenu;
  VoidCallback? get onReply => widget.onReply;

  final _taps = <String, TapGestureRecognizer>{};

  @override
  void dispose() {
    for (final t in _taps.values) {
      t.dispose();
    }
    super.dispose();
  }

  /// The text, with links that can be tapped.
  List<InlineSpan> _spans(BuildContext context) {
    final out = <InlineSpan>[];
    var at = 0;
    for (final l in linksIn(m.text)) {
      out
        ..add(TextSpan(text: m.text.substring(at, l.start)))
        ..add(
          TextSpan(
            text: l.link,
            style: const TextStyle(decoration: TextDecoration.underline),
            recognizer: _taps.putIfAbsent(l.link, TapGestureRecognizer.new)..onTap = () => openLink(this.context, store, l.link),
          ),
        );
      at = l.end;
    }
    return out..add(TextSpan(text: m.text.substring(at)));
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final mine = m.isMine;
    final file = m.deleted ? null : m.file;
    final replied = m.replyTo == null ? null : chat.find(m.replyTo!);
    final onlyEmoji = file == null && !m.deleted && m.replyTo == null && _isEmoji(m.text);
    final text = mine ? ink : l.text;
    final soft = onlyEmoji || !mine ? l.faint : ink.withValues(alpha: .78);

    final meta = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        if (m.goesAt != null || m.vanish != null) Icon(Icons.timer_outlined, size: 13, color: soft, semanticLabel: 'Disappears'),
        Text(
          '${m.edited && !m.deleted ? 'edited ' : ''}${clock(context, m.at)}',
          textScaler: TextScaler.noScaling,
          style: TextStyle(fontSize: 12.5, color: soft),
        ),
        if (mine && !m.deleted) Ticks(store.stateOf(chat, m), color: soft, failed: onlyEmoji ? l.warn : const Color(0xFF7A0C06)),
      ],
    );

    Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (chat.isGroup && !mine && isFirst)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 6,
              children: [
                Morph(store.isChecked(m.from) ? checkedShape(m.from!) : unchecked, color: hueFor(m.from!), size: 15),
                Flexible(
                  child: Text(
                    store.nameOf(m.from),
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: text),
                  ),
                ),
              ],
            ),
          ),
        if (m.replyTo != null && !m.deleted)
          Container(
            margin: const EdgeInsets.only(bottom: 6, top: 3),
            padding: const EdgeInsets.fromLTRB(12, 7, 13, 8),
            decoration: BoxDecoration(color: text.withValues(alpha: .09), borderRadius: BorderRadius.circular(16)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (replied != null)
                  Text(
                    store.nameOf(replied.from),
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: text),
                  ),
                Text(
                  replied == null ? 'Earlier message' : shortText(replied),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15, color: text),
                ),
              ],
            ),
          ),
        if (file != null)
          file.isImage
              ? _Photo(store, chat, m, onReply)
              : voiceOf(file) != null
              ? VoiceRow(store, m, color: text, button: mine ? ink : hue, onButton: mine ? hue : ink)
              : _FileRow(store, m, ink: text, soft: soft),
        if (m.warnings.isNotEmpty && !m.deleted) _Warning(m.warnings),
        Stack(
          children: [
            Padding(
              padding: EdgeInsets.only(bottom: m.text.isEmpty && !m.deleted ? 17 : 0),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      children: m.deleted ? null : _spans(context),
                      text: m.deleted ? 'Message deleted' : null,
                      style: TextStyle(
                        fontSize: onlyEmoji ? 52 : 17.5,
                        height: onlyEmoji ? 1.2 : 1.3,
                        color: m.deleted ? soft : text,
                        fontStyle: m.deleted ? FontStyle.italic : null,
                      ),
                    ),
                    // Keeps the last line clear of the time.
                    WidgetSpan(
                      child: Visibility.maintain(
                        visible: false,
                        child: Padding(padding: const EdgeInsets.only(left: 12), child: meta),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(right: 0, bottom: 0, child: meta),
          ],
        ),
      ],
    );

    const big = Radius.circular(24), small = Radius.circular(8);
    body = AnimatedContainer(
      duration: ms(context, 250),
      padding: onlyEmoji ? const EdgeInsets.all(4) : const EdgeInsets.fromLTRB(16, 10, 15, 9),
      decoration: BoxDecoration(
        color: onlyEmoji
            ? Colors.transparent
            : mine
            ? hue
            : l.raised,
        borderRadius: BorderRadius.only(
          topLeft: !mine && !isFirst ? small : big,
          topRight: mine && !isFirst ? small : big,
          bottomLeft: mine ? big : small,
          bottomRight: mine ? small : big,
        ),
      ),
      child: body,
    );

    final counts = <String, int>{};
    for (final e in m.reactions.values) {
      counts[e] = (counts[e] ?? 0) + 1;
    }
    final said = [for (final c in counts.entries) '${c.key}${c.value > 1 ? ' ${c.value}' : ''}'].join(' ');

    // A disappearing message gets smaller as its time runs out.
    final life = m.vanish?.inMilliseconds ?? 0;
    final left = m.goesAt == null || life == 0 ? 1.0 : (m.goesAt!.difference(DateTime.now()).inMilliseconds / life).clamp(0.0, 1.0);
    final side = mine ? Alignment.centerRight : Alignment.centerLeft;
    return Padding(
      padding: EdgeInsets.only(top: isFirst ? 9 : 3, bottom: counts.isEmpty ? 0 : 22),
      child: Align(
        alignment: side,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: math.min(MediaQuery.sizeOf(context).width * .8, 500)),
          child: AnimatedScale(
            scale: .84 + .16 * left,
            alignment: side,
            duration: ms(context, 600),
            child: GestureDetector(
              onTap: onTap,
              onLongPress: onMenu,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  body,
                  // Always there, so that the first reaction bursts too.
                  Positioned(
                    bottom: -21,
                    right: mine ? 16 : null,
                    left: mine ? null : 16,
                    child: Burst(
                      said,
                      color: hue,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                        decoration: BoxDecoration(
                          color: l.raised,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: l.page, width: 2.5),
                        ),
                        child: Text(said, style: TextStyle(fontSize: 14.5, color: l.text)),
                      ),
                    ),
                  ),
                ],
              ),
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
  const _Photo(this.store, this.chat, this.m, this.onReply);
  final ChatStore store;
  final Chat chat;
  final Msg m;
  final VoidCallback? onReply;

  @override
  Widget build(BuildContext context) {
    final file = m.file!;
    Widget box(Widget child) =>
        Container(width: 272, height: 196, alignment: Alignment.center, color: Colors.black.withValues(alpha: .12), child: child);
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 5),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(17),
        child: file.stored == null
            ? box(Text(file.isElsewhere ? 'Photo is on your phone' : 'Photo on its way'))
            : FutureBuilder(
                future: store.file(file.stored!),
                builder: (context, r) => r.connectionState != ConnectionState.done
                    ? box(const SizedBox.shrink())
                    : r.data == null
                    ? box(const Text('Photo not available'))
                    : GestureDetector(
                        onTap: () => Navigator.of(context).push(
                          GrowRoute<void>(
                            from: placeOf(context),
                            color: Colors.black,
                            builder: (_) => PhotoPage(store, chat, m, onReply: onReply),
                          ),
                        ),
                        child: Image.memory(
                          r.data!,
                          width: 272,
                          height: 196,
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
  const _FileRow(this.store, this.m, {required this.ink, required this.soft});
  final ChatStore store;
  final Msg m;
  final Color ink, soft;

  @override
  Widget build(BuildContext context) {
    final file = m.file!;
    final size = sizeOf(file);
    return GestureDetector(
      onTap: file.stored == null ? null : () => shareOut(context, store, m),
      child: Padding(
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
                  Text(
                    safeName(file.name),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: ink, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    file.stored == null ? (file.isElsewhere ? '$size, on your phone' : '$size, on its way') : size,
                    style: TextStyle(color: soft, fontSize: 14),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Warning extends StatelessWidget {
  const _Warning(this.warnings);
  final List<String> warnings;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(top: 3, bottom: 6),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
    decoration: BoxDecoration(color: const Color(0xFFFFE3A8), borderRadius: BorderRadius.circular(16)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 8,
      children: [
        const Icon(Icons.warning_amber_rounded, size: 18, color: Color(0xFF5A3A00)),
        Flexible(
          child: Text(
            '${{for (final w in warnings) plainWarning(w)}.join('. ')}. Ask before you open it.',
            style: const TextStyle(fontSize: 15, color: Color(0xFF3D2800)),
          ),
        ),
      ],
    ),
  );
}
