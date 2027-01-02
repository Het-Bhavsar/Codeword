import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'chat.dart';
import 'code.dart';
import 'look.dart';
import 'media.dart';
import 'motion.dart';
import 'names.dart';
import 'near.dart';
import 'people.dart';
import 'settings.dart';
import 'store.dart';

int seedOf(Chat c) => c.contact ?? c.group!.codeUnits.fold(3, (a, b) => a + b);

Petal shapeOf(ChatStore s, Chat c) => c.isGroup
    ? groupShape
    : s.isChecked(c.contact)
    ? checkedShape(c.contact!)
    : unchecked;

Future<void> openChat(BuildContext context, ChatStore store, Chat c, [Rect? Function()? from]) => Navigator.of(context).push(
  GrowRoute<void>(
    from: from,
    shape: shapeOf(store, c),
    color: hueFor(seedOf(c)),
    builder: (_) => Tinted(hueFor(seedOf(c)), child: ChatPage(store, c)),
  ),
);

class HomePage extends StatefulWidget {
  const HomePage(this.store, {super.key});
  final ChatStore store;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  String? _find;
  bool _isNew = true;

  ChatStore get s => widget.store;

  @override
  void initState() {
    super.initState();
    // Rows spring in once, and not each time the list changes.
    WidgetsBinding.instance.addPostFrameCallback((_) => _isNew = false);
  }

  Timer? _pull;

  @override
  void dispose() {
    _pull?.cancel();
    super.dispose();
  }

  /// Pulling the list down and holding it there opens the hidden chats. It
  /// does so whether there are any or not, so that it gives nothing away.
  bool _onPull(ScrollNotification n) {
    final isHeld = n is ScrollUpdateNotification && n.dragDetails != null && n.metrics.pixels < n.metrics.minScrollExtent - 60;
    if (n is OverscrollNotification) return false;
    if (!isHeld) {
      _pull?.cancel();
      _pull = null;
    } else {
      _pull ??= Timer(const Duration(milliseconds: 900), () {
        HapticFeedback.mediumImpact();
        openHidden(context, s);
      });
    }
    return false;
  }

  void _go(BuildContext from, Widget page) {
    Navigator.of(context).push(GrowRoute<void>(from: placeOf(from), color: Look.of(context).raised, builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final find = _find?.toLowerCase();
    final all = s.chats;
    // Large text needs the room for the list, which marks people in range too.
    final roomy =
        (MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom) / MediaQuery.textScalerOf(context).scale(1) >= 620;
    final near = find != null || !roomy ? const <Chat>[] : all.where((c) => !c.isGroup && s.isNearby(c.contact!)).take(mostNear).toList();
    // By number, so that nobody changes place while messages arrive.
    final people = [...near]..sort((a, b) => a.contact!.compareTo(b.contact!));
    bool hit(Chat c) => s.titleOf(c).toLowerCase().contains(find!) || c.messages.any((m) => m.text.toLowerCase().contains(find));
    final rows = all.where((c) => find == null || find.isEmpty ? !near.contains(c) : hit(c)).toList();
    return PopScope(
      canPop: _find == null,
      onPopInvokedWithResult: (did, _) => did ? null : setState(() => _find = null),
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_find == null)
                MediaQuery.withClampedTextScaling(maxScaleFactor: 1.15, child: _Top(s, near.isEmpty ? 'Chats' : 'Near you'))
              else
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: PopIn(
                    from: const Offset(0, 40),
                    scale: .8,
                    child: TextField(
                      autofocus: true,
                      onChanged: (t) => setState(() => _find = t),
                      enableIMEPersonalizedLearning: false,
                      decoration: InputDecoration(
                        hintText: 'Search',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: IconButton(
                          tooltip: 'Stop searching',
                          icon: const Icon(Icons.close),
                          onPressed: () => setState(() => _find = null),
                        ),
                      ),
                    ),
                  ),
                ),
              if (_find == null && s.lost.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: Notice(
                    'Add these people again: ${s.lost.join(', ')}. Your phones had not been in touch, so they could not come back.',
                    action: 'OK',
                    onAction: s.forgetLost,
                  ),
                ),
              if (_find == null && s.names.asked.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
                  child: Builder(
                    builder: (here) => Press(
                      onTap: () => _go(here, AskedPage(s)),
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(12, 12, 18, 12),
                        decoration: BoxDecoration(color: sun, borderRadius: BorderRadius.circular(30)),
                        child: Row(
                          spacing: 14,
                          children: [
                            const Morph(
                              Petal(6, .1),
                              color: ink,
                              size: 46,
                              child: Icon(Icons.waving_hand, color: sun, size: 22),
                            ),
                            Expanded(
                              child: Text(
                                s.names.asked.length == 1
                                    ? '${s.names.asked[0].name} wants to chat'
                                    : '${s.names.asked.length} people want to chat',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: ink, fontSize: 18, height: 1.2, fontWeight: FontWeight.w700),
                              ),
                            ),
                            const Icon(Icons.chevron_right, color: ink),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              AnimatedSize(
                duration: ms(context, 420),
                curve: Curves.easeInOutCubicEmphasized,
                clipBehavior: Clip.none,
                child: SizedBox(
                  width: double.infinity,
                  height: nearHeight(people.length),
                  child: people.isEmpty
                      ? null
                      : NearField(
                          people: [
                            for (final c in people)
                              Someone(
                                c.contact!,
                                s.titleOf(c),
                                picture: s.faceOf(c.contact),
                                isChecked: s.isChecked(c.contact),
                                unread: c.unread,
                              ),
                          ],
                          onOpen: (who, from) => openChat(context, s, s.chatWith(contact: who.id), from),
                        ),
                ),
              ),
              if (near.isNotEmpty && rows.isNotEmpty)
                const Padding(
                  padding: EdgeInsets.fromLTRB(22, 8, 22, 4),
                  child: Text('Everyone else', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                ),
              Expanded(
                child: NotificationListener<ScrollNotification>(
                  onNotification: find == null ? _onPull : null,
                  child: all.isEmpty
                      ? const _Empty()
                      : rows.isEmpty && find != null
                      ? Center(
                          child: Text('Nothing found', style: TextStyle(color: l.faint, fontSize: 17)),
                        )
                      : ListView.builder(
                          physics: _pulls,
                          padding: const EdgeInsets.fromLTRB(10, 2, 10, 12),
                          itemCount: rows.length,
                          findChildIndexCallback: (key) {
                            final i = rows.indexWhere((c) => ValueKey(c.key) == key);
                            return i < 0 ? null : i;
                          },
                          itemBuilder: (context, i) => PopIn(
                            key: ValueKey(rows[i].key),
                            isOn: _isNew,
                            delay: 40 * i.clamp(0, 9),
                            scale: .9,
                            child: _ChatRow(s, rows[i]),
                          ),
                        ),
                ),
              ),
              if (_find == null) _dock(context, l),
            ],
          ),
        ),
      ),
    );
  }

  Widget _dock(BuildContext context, Look l) => SafeArea(
    top: false,
    minimum: const EdgeInsets.only(bottom: 14),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
      child: Row(
        spacing: 10,
        children: [
          RoundButton(Icons.search, tooltip: 'Search', size: 58, onTap: s.chats.isEmpty ? null : () => setState(() => _find = '')),
          Expanded(
            child: Builder(
              builder: (here) => Press(
                tooltip: 'Add someone',
                onTap: () => s.isLinked
                    ? toast(context, 'Add people on your main phone. They show up here by themselves.')
                    : Navigator.of(context).push(
                        GrowRoute<void>(
                          from: placeOf(here),
                          color: sun,
                          builder: (_) => Theme(data: sunTheme(), child: WaysPage(s)),
                        ),
                      ),
                child: Container(
                  height: 58,
                  decoration: BoxDecoration(color: l.text, borderRadius: BorderRadius.circular(29)),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: 6,
                    children: [
                      Icon(Icons.add, color: l.page),
                      Text(
                        'Add',
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(color: l.page, fontSize: 19, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Builder(
            builder: (here) => RoundButton(
              Icons.group_add_outlined,
              tooltip: 'New group',
              size: 58,
              onTap: s.people.isEmpty ? null : () => _go(here, NewGroupPage(s)),
            ),
          ),
          Builder(
            builder: (here) => RoundButton(Icons.tune, tooltip: 'Settings', size: 58, onTap: () => _go(here, SettingsPage(s))),
          ),
        ],
      ),
    ),
  );
}

/// Lets even a short list be pulled.
const _pulls = BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics());

/// Asks for a face or the PIN, and then shows the hidden chats.
Future<void> openHidden(BuildContext context, ChatStore s) async {
  if (!(s.status?.hasPin ?? false)) return toast(context, 'Nothing here. Set a PIN in settings to be able to hide chats.');
  final nav = Navigator.of(context);
  if (!await s.checkFace('Open hidden chats')) {
    if (!context.mounted || await askPin(context, s, title: 'Your PIN') == null) return;
  }
  // It may have been locked meanwhile.
  if (!nav.mounted || s.stage != Stage.ready) return;
  s.showHidden(true);
  await nav.push(
    GrowRoute<void>(
      color: themeFor(Brightness.dark).scaffoldBackgroundColor,
      builder: (_) => Theme(data: themeFor(Brightness.dark), child: HiddenPage(s)),
    ),
  );
  s.showHidden(false);
}

class HiddenPage extends StatefulWidget {
  const HiddenPage(this.store, {super.key});
  final ChatStore store;

  @override
  State<HiddenPage> createState() => _HiddenPageState();
}

class _HiddenPageState extends State<HiddenPage> {
  @override
  void initState() {
    super.initState();
    widget.store.addListener(_check);
  }

  @override
  void dispose() {
    widget.store.removeListener(_check);
    super.dispose();
  }

  /// Leaving the app closes this, and a hidden chat opened from it.
  void _check() {
    if (widget.store.isShowingHidden || !mounted) return;
    widget.store.removeListener(_check);
    Navigator.of(context).popUntil((r) => r.isFirst);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.store,
    builder: (context, _) {
      final l = Look.of(context);
      final all = widget.store.hiddenChats;
      return Scaffold(
        appBar: AppBar(title: const Text('Hidden chats')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(10, 4, 10, 20),
            children: [
              if (all.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 90, 20, 0),
                  child: Column(
                    spacing: 18,
                    children: [
                      Morph(
                        const Petal(6, .1),
                        color: hues[4],
                        size: 120,
                        child: const Icon(Icons.visibility_off_outlined, color: ink, size: 54),
                      ),
                      Text(
                        'No hidden chats. To hide one, open it, tap the name at the top and turn on “Hide this chat”.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: l.faint, fontSize: 17.5, height: 1.4),
                      ),
                    ],
                  ),
                )
              else ...[
                for (final c in all) _ChatRow(widget.store, c),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 24, 12, 0),
                  child: Text(
                    'You get no sign of new messages here. Someone who knows your PIN, or takes the phone apart, can still find these chats.',
                    style: TextStyle(color: l.faint, fontSize: 15.5, height: 1.4),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );
}

/// The title, and what is carrying messages right now.
class _Top extends StatelessWidget {
  const _Top(this.store, this.title);
  final ChatStore store;
  final String title;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final st = store.status;
    final (text, more, color) = store.isOnline
        ? ('Internet on', 'Messages and photos go over the internet, and over Bluetooth to people in range.', hues[2])
        : st?.isOnline ?? false
        ? ('Bluetooth only', 'No server is set, so only text works, over Bluetooth. You can set one in Settings, Server.', hues[1])
        : ('No internet', 'Text still works over Bluetooth. Photos and files have to wait.', hues[1]);
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 16, 16, 8),
      child: Row(
        children: [
          Expanded(
            child: AnimatedSwitcher(
              duration: ms(context, 300),
              layoutBuilder: (now, old) => Stack(alignment: Alignment.centerLeft, children: [...old, ?now]),
              child: Text(
                title,
                key: ValueKey(title),
                style: const TextStyle(fontSize: 34, height: 1.1, fontWeight: FontWeight.w800),
              ),
            ),
          ),
          if (st != null)
            Press(
              onTap: () => toast(context, more),
              child: Container(
                height: 46,
                padding: const EdgeInsets.only(left: 13, right: 16),
                decoration: BoxDecoration(color: l.raised, borderRadius: BorderRadius.circular(23)),
                child: Row(
                  spacing: 9,
                  children: [
                    Morph(store.isOnline ? const Petal(6, .14) : unchecked, color: color, size: 17, spins: 1),
                    Text(text, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      physics: _pulls,
      padding: const EdgeInsets.all(32),
      child: Column(
        children: [
          const Cluster(size: 190),
          const SizedBox(height: 24),
          const Text('No chats yet', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(
            'Tap Add and swap codes with someone. No phone number needed.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Look.of(context).faint, fontSize: 17, height: 1.35),
          ),
        ],
      ),
    ),
  );
}

/// One line for a message, as the chat list and replies show it.
String shortText(Msg m) => m.deleted
    ? 'Message deleted'
    : m.text.isNotEmpty
    ? m.text
    : m.file == null
    ? ''
    : m.file!.isImage
    ? 'Photo'
    : voiceOf(m.file) != null
    ? 'Voice note'
    : m.file!.name;

class _ChatRow extends StatelessWidget {
  const _ChatRow(this.store, this.chat);
  final ChatStore store;
  final Chat chat;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final m = chat.last;
    final day = m == null ? '' : dayName(m.at, DateTime.now());
    final title = store.titleOf(chat);
    final hue = hueFor(seedOf(chat));
    final face = GlobalObjectKey((store, chat.key));
    // Large text needs the whole width for the name.
    final large = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final when = m == null ? '' : (day == 'Today' ? clock(context, m.at) : day);
    return Press(
      onTap: () => openChat(context, store, chat, placeOf(face.currentContext!)),
      onLongPress: () {
        HapticFeedback.mediumImpact();
        showModalBottomSheet<void>(
          context: context,
          builder: (sheet) => SafeArea(
            left: false,
            right: false,
            minimum: const EdgeInsets.symmetric(vertical: 12),
            child: ListTile(
              leading: Icon(chat.isPinned ? Icons.push_pin : Icons.push_pin_outlined),
              title: Text(chat.isPinned ? 'Unpin $title' : 'Pin $title to the top'),
              onTap: () {
                Navigator.pop(sheet);
                store.setPinned(chat, !chat.isPinned);
              },
            ),
          ),
        );
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          spacing: 14,
          children: [
            Avatar(
              title,
              key: face,
              picture: store.faceOf(chat.contact),
              seed: seedOf(chat),
              size: 56,
              isGroup: chat.isGroup,
              isChecked: store.isChecked(chat.contact),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Row(
                    spacing: 5,
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 19, height: 1.2, fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (!chat.isGroup && store.isNearby(chat.contact!)) const Icon(Icons.bluetooth, size: 18, semanticLabel: 'In range'),
                      if (chat.isPinned) Icon(Icons.push_pin, size: 17, color: l.faint, semanticLabel: 'Pinned'),
                    ],
                  ),
                  Row(
                    children: [
                      if (m != null && m.isMine && !m.deleted) ...[
                        Ticks(store.stateOf(chat, m), color: l.faint, failed: l.warn),
                        const SizedBox(width: 6),
                      ],
                      if (m?.file != null && !m!.deleted) ...[
                        Icon(m.file!.isImage ? Icons.photo : Icons.attach_file, size: 16, color: l.faint),
                        const SizedBox(width: 3),
                      ],
                      Expanded(
                        child: Text(
                          m == null ? 'Say hello' : '${chat.isGroup && !m.isMine ? '${store.nameOf(m.from)}: ' : ''}${shortText(m)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            color: chat.unread > 0 ? l.text : l.faint,
                            fontWeight: chat.unread > 0 ? FontWeight.w600 : null,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (m != null && large) Text(when, style: TextStyle(fontSize: 14, color: l.faint)),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              spacing: 4,
              children: [
                if (m != null && !large) Text(when, style: TextStyle(fontSize: 14, color: l.faint)),
                if (chat.unread > 0)
                  PopIn(
                    key: ValueKey(chat.unread),
                    from: Offset.zero,
                    scale: 0,
                    turn: -1.5,
                    curve: bouncy,
                    child: Morph(
                      const Petal(8, .07),
                      color: hue,
                      size: 30,
                      child: Text(
                        '${chat.unread}',
                        semanticsLabel: '${chat.unread} new',
                        textScaler: TextScaler.noScaling,
                        style: const TextStyle(fontSize: 14, height: 1.1, fontWeight: FontWeight.w700, color: ink),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
