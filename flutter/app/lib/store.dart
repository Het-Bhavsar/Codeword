import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:mesh_ble/mesh_ble.dart';

enum MsgState { waiting, delivered, read, failed }

class Attachment {
  Attachment(this.id, this.name, this.mime, this.size, this.stored);

  final String id;
  final String name;
  final String mime;
  final int size;

  /// Where the phone keeps it. Null until it has arrived.
  int? stored;

  bool get isImage => const ['image/jpeg', 'image/png', 'image/gif', 'image/webp'].contains(mime);

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'mime': mime, 'size': size, 'stored': stored};
  static Attachment from(Map<String, dynamic> j) =>
      Attachment(j['id'] as String, j['name'] as String, j['mime'] as String, j['size'] as int, j['stored'] as int?);
}

class Msg {
  Msg(this.id, {required this.from, required this.text, required this.at, this.replyTo, this.file, this.vanish});

  final String id;

  /// The contact who wrote it, or null for this phone.
  final int? from;
  String text;
  final DateTime at;
  final String? replyTo;
  final Attachment? file;

  /// How long it stays: from sending for one's own, from reading for others'.
  final Duration? vanish;
  DateTime? goesAt;
  List<String> warnings = [];

  /// Emoji by contact, with 0 for this phone.
  Map<int, String> reactions = {};
  bool edited = false;
  bool deleted = false;

  // For one's own messages.
  Set<int> delivered = {};
  bool read = false;
  bool failed = false;

  /// How it, or for one's own its receipt, reached this phone.
  MeshVia? via;

  bool get isMine => from == null;

  Map<String, dynamic> toJson() => {
    'id': id,
    'from': ?from,
    'text': text,
    'at': at.millisecondsSinceEpoch,
    're': ?replyTo,
    'file': ?file?.toJson(),
    'vanish': ?vanish?.inSeconds,
    'goes': ?goesAt?.millisecondsSinceEpoch,
    if (warnings.isNotEmpty) 'warn': warnings,
    if (reactions.isNotEmpty) 'react': {for (final r in reactions.entries) '${r.key}': r.value},
    if (edited) 'edited': true,
    if (deleted) 'deleted': true,
    if (delivered.isNotEmpty) 'got': delivered.toList(),
    if (read) 'read': true,
    if (failed) 'failed': true,
    'via': ?via?.name,
  };

  static Msg from_(Map<String, dynamic> j) {
    final goes = j['goes'] as int?;
    return Msg(
        j['id'] as String,
        from: j['from'] as int?,
        text: j['text'] as String,
        at: DateTime.fromMillisecondsSinceEpoch(j['at'] as int),
        replyTo: j['re'] as String?,
        file: j['file'] == null ? null : Attachment.from(j['file'] as Map<String, dynamic>),
        vanish: j['vanish'] == null ? null : Duration(seconds: j['vanish'] as int),
      )
      ..goesAt = goes == null ? null : DateTime.fromMillisecondsSinceEpoch(goes)
      ..warnings = [...?(j['warn'] as List?)?.cast<String>()]
      ..reactions = {
        for (final r in ((j['react'] as Map<String, dynamic>?) ?? {}).entries) int.parse(r.key): r.value as String,
      }
      ..edited = j['edited'] == true
      ..deleted = j['deleted'] == true
      ..delivered = {...?(j['got'] as List?)?.cast<int>()}
      ..read = j['read'] == true
      ..failed = j['failed'] == true
      ..via = MeshVia.values.asNameMap()[j['via']];
  }
}

/// A conversation with one contact or one group.
class Chat {
  Chat({this.contact, this.group}) : assert((contact == null) != (group == null));

  final int? contact;
  final String? group;
  final List<Msg> messages = [];
  int unread = 0;
  Duration? vanish;

  bool get isGroup => group != null;
  String get key => isGroup ? 'g$group' : 'c$contact';
  Msg? get last => messages.isEmpty ? null : messages.last;
  Msg? find(String id) => messages.where((m) => m.id == id).firstOrNull;

  Map<String, dynamic> toJson() => {
    'contact': ?contact,
    'group': ?group,
    'unread': unread,
    'vanish': ?vanish?.inSeconds,
    'messages': [for (final m in messages) m.toJson()],
  };

  static Chat from(Map<String, dynamic> j) {
    final c = Chat(contact: j['contact'] as int?, group: j['group'] as String?)
      ..unread = j['unread'] as int
      ..vanish = j['vanish'] == null ? null : Duration(seconds: j['vanish'] as int);
    c.messages.addAll([for (final m in j['messages'] as List) Msg.from_(m as Map<String, dynamic>)]);
    return c;
  }
}

enum Stage { loading, welcome, locked, ready }

/// Everything the screens show. The engine keeps no history, so this does, and
/// saves it through the engine so that it sits behind the PIN.
class ChatStore extends ChangeNotifier {
  final mesh = MeshBle.instance;

  Stage stage = Stage.loading;
  MeshStatus? status;
  String? problem;
  Map<int, MeshContact> contacts = {};
  Map<String, MeshGroup> groups = {};
  final Map<String, Chat> _chats = {};

  /// `system`, `light` or `dark`. Kept with the chats.
  String look = 'system';

  /// Safety numbers compared face to face, by contact. A changed number no
  /// longer matches, so the person shows as not checked again.
  final Map<int, String> _checked = {};

  Chat? _open;
  StreamSubscription<MeshEvent>? _events;
  Timer? _timer;
  Future<void> _work = Future.value();
  final Map<int, Future<Uint8List?>> _files = {};

  bool get isOnline => status?.isOnline == true && status?.relay != null;
  bool isNearby(int contact) => status?.nearby.contains(contact) ?? false;

  bool isChecked(int? contact) => contact != null && _checked[contact] != null && _checked[contact] == contacts[contact]?.safetyNumber;

  Future<void> setChecked(int contact, bool on) => _do(() async {
    final number = contacts[contact]?.safetyNumber;
    on && number != null ? _checked[contact] = number : _checked.remove(contact);
  });

  List<Chat> get chats {
    DateTime when(Chat c) => c.last?.at ?? DateTime(1970);
    return _chats.values.where((c) => c.isGroup ? groups.containsKey(c.group) : contacts.containsKey(c.contact)).toList()
      ..sort((a, b) => when(b).compareTo(when(a)));
  }

  Chat chatWith({int? contact, String? group}) {
    final c = Chat(contact: contact, group: group);
    return _chats.putIfAbsent(c.key, () => c);
  }

  String titleOf(Chat c) => c.isGroup ? groups[c.group]?.name ?? 'Group' : contacts[c.contact]?.name ?? 'Removed contact';
  String nameOf(int? contact) => contact == null ? 'You' : contacts[contact]?.name ?? 'Someone';

  MsgState stateOf(Chat c, Msg m) {
    if (m.failed) return MsgState.failed;
    if (m.read) return MsgState.read;
    final all = c.isGroup ? groups[c.group]?.members ?? [] : [c.contact!];
    return all.isNotEmpty && m.delivered.containsAll(all) ? MsgState.delivered : MsgState.waiting;
  }

  // Starting and locking.

  Future<void> begin() async {
    if (!await mesh.isSetUp()) return _go(Stage.welcome);
    await start('');
  }

  Future<void> start(String name) async {
    problem = null;
    try {
      await mesh.askPermissions();
      await mesh.start(name);
      await _enter();
    } on MeshException catch (e) {
      problem = e.code;
      notifyListeners();
    }
  }

  Future<void> _enter() async {
    status = await mesh.status();
    _timer ??= Timer.periodic(const Duration(seconds: 3), (_) => _tick());
    if (status!.isLocked) return _go(Stage.locked);
    _forget();
    final saved = await mesh.loadChats();
    if (saved.isNotEmpty) {
      final j = jsonDecode(saved) as Map<String, dynamic>;
      look = j['look'] as String;
      for (final c in ((j['checked'] as Map<String, dynamic>?) ?? {}).entries) {
        _checked[int.parse(c.key)] = c.value as String;
      }
      for (final c in j['chats'] as List) {
        final chat = Chat.from(c as Map<String, dynamic>);
        _chats[chat.key] = chat;
      }
    }
    await _people();
    _go(Stage.ready);
    // Subscribing afresh each time replays whatever was not acknowledged.
    late final StreamSubscription<MeshEvent> mine;
    mine = _events = mesh.events().listen((e) => _queue(() async {
      if (_events != mine) return;
      await _apply(e);
      if (e.id > 0) {
        await save();
        await mesh.acknowledge(e);
      }
      notifyListeners();
    }));
  }

  void _forget() {
    _events?.cancel();
    _events = null;
    _open = null;
    _chats.clear();
    _checked.clear();
    _files.clear();
    contacts = {};
    groups = {};
  }

  Future<void> lock() async {
    await _work;
    await mesh.lock();
    _forget();
    _go(Stage.locked);
  }

  /// Returns what went wrong, if anything.
  Future<String?> unlock(String pin) async {
    try {
      await mesh.unlock(pin);
    } on MeshException catch (e) {
      return e.code == 'Wait' ? 'Too many tries. Wait a little.' : 'Wrong PIN';
    }
    await _enter();
    return null;
  }

  Future<void> wipe() async {
    await mesh.wipe();
    _forget();
    _timer?.cancel();
    _timer = null;
    status = null;
    _go(Stage.welcome);
  }

  void _go(Stage s) {
    stage = s;
    notifyListeners();
  }

  Future<void> _queue(Future<void> Function() job) => _work = _work.then((_) => job()).catchError((Object e) {
    problem = e is MeshException ? e.code : '$e';
    notifyListeners();
  });

  Future<void> save() => mesh.saveChats(jsonEncode({'look': look, 'checked': {for (final c in _checked.entries) '${c.key}': c.value}, 'chats': [for (final c in _chats.values) c.toJson()]}));

  Future<void> _people() async {
    contacts = {for (final c in await mesh.contacts()) c.id: c};
    groups = {for (final g in await mesh.groups()) g.id: g};
    for (final c in contacts.keys) {
      chatWith(contact: c);
    }
    for (final g in groups.keys) {
      chatWith(group: g);
    }
  }

  Future<void> _tick() async {
    try {
      status = await mesh.status();
      if (stage == Stage.ready && !status!.isLocked) await sweep(DateTime.now());
      notifyListeners();
    } on MeshException {
      // Being wiped or stopped.
    }
  }

  /// Deletes disappearing messages whose time is up.
  Future<void> sweep(DateTime now) async {
    var changed = false;
    for (final c in _chats.values) {
      for (final m in c.messages.where((m) => m.goesAt != null && !now.isBefore(m.goesAt!)).toList()) {
        c.messages.remove(m);
        _dropFile(m);
        changed = true;
      }
    }
    if (changed) await save();
  }

  void _dropFile(Msg m) {
    final stored = m.file?.stored;
    if (stored == null) return;
    _files.remove(stored);
    mesh.deleteFile(stored).ignore();
  }

  // What arrives.

  Future<void> _apply(MeshEvent e) async {
    switch (e) {
      case MeshMessage():
        if (!contacts.containsKey(e.contact) || (e.group != null && !groups.containsKey(e.group))) await _people();
        final c = chatWith(contact: e.group == null ? e.contact : null, group: e.group);
        if (c.messages.any((m) => m.id == e.messageId && m.from == e.contact)) return;
        final f = e.file;
        final m = Msg(
          e.messageId,
          from: e.contact,
          text: e.text,
          // A wrong clock on the other phone must not put it in the future.
          at: e.sentAt.isAfter(DateTime.now()) ? DateTime.now() : e.sentAt,
          replyTo: e.replyTo,
          file: f == null ? null : Attachment(f.id, f.name, f.mime, f.size, null),
          vanish: e.vanishAfter,
        )
          ..warnings = [...e.warnings]
          ..via = e.via;
        final at = c.messages.lastIndexWhere((o) => !o.at.isAfter(m.at));
        c.messages.insert(at + 1, m);
        c.unread++;
        if (c == _open) await _seen(c);
      case MeshChange():
        final c = chatWith(contact: e.group == null ? e.contact : null, group: e.group);
        final m = c.find(e.messageId);
        if (m == null) return;
        switch (e.kind) {
          case MeshChangeKind.reaction:
            e.text.isEmpty ? m.reactions.remove(e.contact) : m.reactions[e.contact] = e.text;
          case MeshChangeKind.edit when m.from == e.contact && !m.deleted:
            m
              ..text = e.text
              ..edited = true;
          case MeshChangeKind.delete when m.from == e.contact:
            _erase(m);
          case MeshChangeKind.read when m.isMine && !c.isGroup:
            for (final o in c.messages.where((o) => o.isMine && !o.at.isAfter(m.at) && !o.failed)) {
              o.read = true;
            }
          default:
        }
      case MeshFileReady():
        for (final m in _chats.values.expand((c) => c.messages)) {
          if (!m.isMine && m.file?.id == e.fileId && m.file!.stored == null) {
            m.file!.stored = e.stored;
            m.warnings.addAll(e.warnings);
          }
        }
      case MeshDelivered():
        _mine(e.messageId)
          ?..delivered.add(e.contact)
          ..via = e.via;
      case MeshExpired():
        _mine(e.messageId)?.failed = true;
      case MeshGroupChanged():
        await _people();
      case MeshUnreadable():
        problem = 'A message from ${nameOf(e.contact)} could not be read.';
      case MeshNearby() || MeshRadioChanged() || MeshLockedMessage():
        status = await mesh.status();
    }
  }

  Msg? _mine(String id) => _chats.values.expand((c) => c.messages).where((m) => m.isMine && m.id == id).firstOrNull;

  void _erase(Msg m) {
    _dropFile(m);
    m
      ..text = ''
      ..deleted = true
      ..warnings = []
      ..reactions = {};
  }

  // What the person does.

  Future<void> open(Chat c) => _queue(() async {
    _open = c;
    if (c.unread == 0) return;
    await _seen(c);
    await save();
    notifyListeners();
  });

  void close(Chat c) {
    if (_open == c) _open = null;
  }

  Future<void> _seen(Chat c) async {
    final now = DateTime.now();
    c.unread = 0;
    for (final m in c.messages.where((m) => !m.isMine && m.vanish != null)) {
      m.goesAt ??= now.add(m.vanish!);
    }
    final last = c.messages.where((m) => !m.isMine).lastOrNull;
    // Groups send none: each would cost a message to every member.
    if (last != null && !c.isGroup) await mesh.markRead(c.contact!, last.id);
  }

  void _add(Chat c, Msg m) {
    if (m.vanish != null) m.goesAt = m.at.add(m.vanish!);
    c.messages.add(m);
  }

  Future<void> send(Chat c, String text, {Msg? replyTo}) => _do(() async {
    final id = c.isGroup
        ? await mesh.sendToGroup(c.group!, text, replyTo: replyTo?.id, vanishAfter: c.vanish)
        : await mesh.send(c.contact!, text, replyTo: replyTo?.id, vanishAfter: c.vanish);
    _add(c, Msg(id, from: null, text: text, at: DateTime.now(), replyTo: replyTo?.id, vanish: c.vanish));
  });

  Future<void> sendFile(Chat c, Uint8List data, String name, String mime, {String caption = ''}) => _do(() async {
    final r = await mesh.sendFile(
      data,
      contact: c.contact,
      group: c.group,
      name: name,
      mime: mime,
      caption: caption,
      vanishAfter: c.vanish,
    );
    final file = Attachment('', name, mime, data.length, r.stored);
    _add(c, Msg(r.messageId, from: null, text: caption, at: DateTime.now(), file: file, vanish: c.vanish));
  });

  Future<void> react(Chat c, Msg m, String emoji) => _do(() async {
    final next = m.reactions[0] == emoji ? '' : emoji;
    await mesh.react(m.id, next, contact: c.contact, group: c.group);
    next.isEmpty ? m.reactions.remove(0) : m.reactions[0] = next;
  });

  Future<void> edit(Chat c, Msg m, String text) => _do(() async {
    await mesh.edit(m.id, text, contact: c.contact, group: c.group);
    m
      ..text = text
      ..edited = true;
  });

  Future<void> delete(Chat c, Msg m, {required bool everywhere}) => _do(() async {
    if (everywhere) {
      await mesh.delete(m.id, contact: c.contact, group: c.group);
      _erase(m);
    } else {
      c.messages.remove(m);
      _dropFile(m);
    }
  });

  Future<void> setVanish(Chat c, Duration? d) => _do(() async => c.vanish = d);
  Future<void> setLook(String l) => _do(() async => look = l);
  Future<void> setRelay(String? url) => _do(() async {
    await mesh.setRelay(url);
    status = await mesh.status();
  });

  Future<void> setPin(String pin, {bool decoy = false}) => _do(() async {
    await (decoy ? mesh.setDecoyPin(pin) : mesh.setPin(pin));
    status = await mesh.status();
  });

  /// An answer to this phone's own invitation finishes adding someone.
  /// Anything else is an invitation, and gets an answer to send back.
  Future<({int contact, String? answer})> useCode(String code) async {
    late ({int contact, String? answer}) done;
    await _do(() async {
      try {
        done = (contact: await mesh.finish(code), answer: null);
      } on MeshException {
        final r = await mesh.accept(code);
        done = (contact: r.contact, answer: r.card);
      }
      await _people();
    });
    return done;
  }

  Future<Chat> newGroup(String name, List<int> members) async {
    late Chat c;
    await _do(() async {
      final id = await mesh.createGroup(name, members);
      await _people();
      c = chatWith(group: id);
    });
    return c;
  }

  Future<void> removeChat(Chat c) => _do(() async {
    c.isGroup ? await mesh.leaveGroup(c.group!) : await mesh.remove(c.contact!);
    c.messages.forEach(_dropFile);
    _chats.remove(c.key);
    _checked.remove(c.contact);
    await _people();
  });

  /// Runs [job] in turn with arriving events, saves, and passes errors on.
  Future<void> _do(Future<void> Function() job) {
    final done = Completer<void>();
    _work = _work.then((_) async {
      try {
        await job();
        await save();
        done.complete();
      } catch (e, s) {
        done.completeError(e, s);
      }
      notifyListeners();
    });
    return done.future;
  }

  /// Opened pictures stay in memory while there are few of them.
  Future<Uint8List?> file(int stored) {
    final f = _files.remove(stored) ?? mesh.openFile(stored);
    if (_files.length > 11) _files.remove(_files.keys.first);
    return _files[stored] = f;
  }

  void clearProblem() {
    problem = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _events?.cancel();
    super.dispose();
  }
}
