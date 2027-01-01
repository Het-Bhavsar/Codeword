import 'package:material_ui/material_ui.dart';

import 'chat.dart';
import 'look.dart';
import 'people.dart';
import 'settings.dart';
import 'store.dart';

class HomePage extends StatefulWidget {
  const HomePage(this.store, {super.key});
  final ChatStore store;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final unread = widget.store.chats.fold(0, (n, c) => n + c.unread);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: IndexedStack(
          index: _tab,
          children: [ChatsTab(widget.store), PeopleTab(widget.store), SettingsTab(widget.store)],
        ),
      ),
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: l.line, width: 0.7))),
        child: NavigationBar(
          height: 62,
          backgroundColor: l.page,
          indicatorColor: Theme.of(context).colorScheme.primary.withValues(alpha: .14),
          selectedIndex: _tab,
          onDestinationSelected: (i) => setState(() => _tab = i),
          destinations: [
            NavigationDestination(
              icon: Badge.count(count: unread, isLabelVisible: unread > 0, child: const Icon(Icons.chat_bubble_outline)),
              selectedIcon: Badge.count(count: unread, isLabelVisible: unread > 0, child: const Icon(Icons.chat_bubble)),
              label: 'Chats',
            ),
            const NavigationDestination(icon: Icon(Icons.people_outline), selectedIcon: Icon(Icons.people), label: 'People'),
            const NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings),
              label: 'Settings',
            ),
          ],
        ),
      ),
    );
  }
}

/// A large title with buttons beside it.
class BigTitle extends StatelessWidget {
  const BigTitle(this.text, {super.key, this.actions = const []});
  final String text;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(18, 10, 8, 6),
    child: Row(
      children: [
        Expanded(
          child: Text(text, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w700, letterSpacing: -.5)),
        ),
        ...actions,
      ],
    ),
  );
}

void openChat(BuildContext context, ChatStore store, Chat c) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ChatPage(store, c)));

class ChatsTab extends StatefulWidget {
  const ChatsTab(this.store, {super.key});
  final ChatStore store;

  @override
  State<ChatsTab> createState() => _ChatsTabState();
}

class _ChatsTabState extends State<ChatsTab> {
  String _find = '';

  @override
  Widget build(BuildContext context) {
    final s = widget.store;
    final l = Look.of(context);
    final find = _find.toLowerCase();
    bool hit(Chat c) =>
        s.titleOf(c).toLowerCase().contains(find) || c.messages.any((m) => m.text.toLowerCase().contains(find));
    final all = s.chats;
    final shown = find.isEmpty ? all : all.where(hit).toList();
    void add() => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => AddPage(s)));
    return Column(
      children: [
        BigTitle(
          'Chats',
          actions: [
            IconButton(
              tooltip: 'New group',
              icon: const Icon(Icons.group_add_outlined),
              onPressed: s.contacts.isEmpty
                  ? null
                  : () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => NewGroupPage(s))),
            ),
            IconButton(tooltip: 'Add someone', icon: const Icon(Icons.person_add_alt_1), onPressed: add),
          ],
        ),
        if (all.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
            child: TextField(
              onChanged: (t) => setState(() => _find = t),
              decoration: const InputDecoration(hintText: 'Search', prefixIcon: Icon(Icons.search), isDense: true),
            ),
          ),
        NetBanner(s),
        Expanded(
          child: all.isEmpty
              ? _Empty(onAdd: add)
              : shown.isEmpty
              ? Center(child: Text('Nothing found', style: TextStyle(color: l.faint)))
              : ListView.separated(
                  itemCount: shown.length,
                  separatorBuilder: (_, _) => const Divider(indent: 82),
                  itemBuilder: (context, i) => _ChatRow(s, shown[i]),
                ),
        ),
      ],
    );
  }
}

/// Says when only Bluetooth is carrying messages.
class NetBanner extends StatelessWidget {
  const NetBanner(this.store, {super.key});
  final ChatStore store;

  @override
  Widget build(BuildContext context) {
    final s = store;
    if (s.status == null || s.isOnline) return const SizedBox.shrink();
    final l = Look.of(context);
    final text = s.status!.isOnline
        ? 'Using Bluetooth only. Text works, photos and files wait for a relay.'
        : 'No internet. Text still works over Bluetooth.';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(color: l.raised, borderRadius: BorderRadius.circular(12)),
      child: Row(
        spacing: 8,
        children: [
          Icon(Icons.bluetooth, size: 18, color: Theme.of(context).colorScheme.primary),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
        ],
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.onAdd});
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(32),
      child: Column(
        children: [
          Icon(Icons.forum_outlined, size: 56, color: Look.of(context).faint),
          const SizedBox(height: 16),
          const Text('No chats yet', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          Text(
            'Add someone by swapping codes. No phone number needed.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Look.of(context).faint),
          ),
          const SizedBox(height: 24),
          FilledButton(onPressed: onAdd, child: const Text('Add someone')),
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
    : m.file!.name;

class _ChatRow extends StatelessWidget {
  const _ChatRow(this.store, this.chat);
  final ChatStore store;
  final Chat chat;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final accent = Theme.of(context).colorScheme.primary;
    final m = chat.last;
    final now = DateTime.now();
    final day = m == null ? '' : dayName(m.at, now);
    final title = store.titleOf(chat);
    return InkWell(
      onTap: () => openChat(context, store, chat),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          spacing: 14,
          children: [
            Avatar(title, isGroup: chat.isGroup, isNearby: !chat.isGroup && store.isNearby(chat.contact!)),
            Expanded(
              child: Column(
                spacing: 3,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (m != null)
                        Text(
                          day == 'Today' ? clock(context, m.at) : day,
                          style: TextStyle(fontSize: 13, color: chat.unread > 0 ? accent : l.faint),
                        ),
                    ],
                  ),
                  Row(
                    children: [
                      if (m != null && m.isMine && !m.deleted) ...[
                        Ticks(store.stateOf(chat, m), color: l.faint, seen: accent, failed: l.warn),
                        const SizedBox(width: 4),
                      ],
                      if (m?.file != null && !m!.deleted) ...[
                        Icon(m.file!.isImage ? Icons.photo : Icons.attach_file, size: 16, color: l.faint),
                        const SizedBox(width: 3),
                      ],
                      Expanded(
                        child: Text(
                          m == null
                              ? 'Say hello'
                              : '${chat.isGroup && !m.isMine ? '${store.nameOf(m.from)}: ' : ''}${shortText(m)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 14.5, color: l.faint),
                        ),
                      ),
                      if (chat.unread > 0)
                        Container(
                          margin: const EdgeInsets.only(left: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          constraints: const BoxConstraints(minWidth: 22),
                          decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(12)),
                          child: Text(
                            '${chat.unread}',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: Theme.of(context).colorScheme.onPrimary,
                            ),
                          ),
                        ),
                    ],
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
