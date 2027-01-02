import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:mesh_ble/mesh_ble.dart';

import 'languages.dart';
import 'look.dart' show hasTor, homeNames, homeRelay, namesOffIn;
import 'media.dart' show voiceOf;
import 'phone.dart';

enum MsgState { waiting, sent, delivered, read, failed }

class Attachment {
  Attachment(this.id, this.name, this.mime, this.size, this.stored);

  final String id;
  final String name;
  final String mime;
  final int size;

  /// Where the phone keeps it. Null until it has arrived.
  int? stored;

  /// Came with the old chats of the main phone, which has the contents.
  bool isElsewhere = false;

  bool get isImage => const ['image/jpeg', 'image/png', 'image/gif', 'image/webp'].contains(mime);

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'mime': mime, 'size': size, 'stored': stored, if (isElsewhere) 'else': true};
  static Attachment from(Map<String, dynamic> j) =>
      Attachment(j['id'] as String, j['name'] as String, j['mime'] as String, j['size'] as int, j['stored'] as int?)
        ..isElsewhere = j['else'] == true;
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
  Set<int> sent = {};
  Set<int> delivered = {};
  bool read = false;
  bool failed = false;

  /// What is said in a voice note. Empty if nothing was understood.
  String? words;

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
    if (sent.isNotEmpty) 'sent': sent.toList(),
    if (delivered.isNotEmpty) 'got': delivered.toList(),
    if (read) 'read': true,
    if (failed) 'failed': true,
    'words': ?words,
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
      ..reactions = {for (final r in ((j['react'] as Map<String, dynamic>?) ?? {}).entries) int.parse(r.key): r.value as String}
      ..edited = j['edited'] == true
      ..deleted = j['deleted'] == true
      ..sent = {...?(j['sent'] as List?)?.cast<int>()}
      ..delivered = {...?(j['got'] as List?)?.cast<int>()}
      ..read = j['read'] == true
      ..failed = j['failed'] == true
      ..words = j['words'] as String?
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

  /// Shown only in the hidden list, and nowhere else.
  bool isHidden = false;

  /// Stays at the top of the list.
  bool isPinned = false;

  /// New messages also go to this person's own AI tool.
  bool isShared = false;

  bool get isGroup => group != null;
  String get key => isGroup ? 'g$group' : 'c$contact';
  Msg? get last => messages.isEmpty ? null : messages.last;
  Msg? find(String id) => messages.where((m) => m.id == id).firstOrNull;

  Map<String, dynamic> toJson() => {
    'contact': ?contact,
    'group': ?group,
    'unread': unread,
    'vanish': ?vanish?.inSeconds,
    if (isHidden) 'hidden': true,
    if (isPinned) 'pinned': true,
    if (isShared) 'shared': true,
    'messages': [for (final m in messages) m.toJson()],
  };

  static Chat from(Map<String, dynamic> j) {
    final c = Chat(contact: j['contact'] as int?, group: j['group'] as String?)
      ..unread = j['unread'] as int
      ..vanish = j['vanish'] == null ? null : Duration(seconds: j['vanish'] as int)
      ..isHidden = j['hidden'] == true
      ..isPinned = j['pinned'] == true
      ..isShared = j['shared'] == true;
    c.messages.addAll([for (final m in j['messages'] as List) Msg.from_(m as Map<String, dynamic>)]);
    return c;
  }
}

/// What someone chose to show. Only their contacts ever get it.
class Profile {
  Profile({this.revision = 0, this.bio = '', this.picture, this.warnings = const []});

  /// The time it was made, so that a newer one always wins.
  final int revision;
  final String bio;

  /// A small square JPEG.
  final Uint8List? picture;
  final List<String> warnings;

  Map<String, dynamic> toJson() => {
    'rev': revision,
    if (bio.isNotEmpty) 'bio': bio,
    if (picture != null) 'pic': base64Encode(picture!),
    if (warnings.isNotEmpty) 'warn': warnings,
  };
  static Profile from(Map<String, dynamic> j) => Profile(
    revision: j['rev'] as int,
    bio: j['bio'] as String? ?? '',
    picture: j['pic'] == null ? null : base64Decode(j['pic'] as String),
    warnings: [...?(j['warn'] as List?)?.cast<String>()],
  );
}

/// How wide profile pictures are.
const faceSize = 224;

/// As sharp as fits into a few messages. Null if even the roughest is too big.
Uint8List? packFace(Uint8List rgba) {
  final i = img.Image.fromBytes(width: faceSize, height: faceSize, bytes: rgba.buffer, bytesOffset: rgba.offsetInBytes, numChannels: 4);
  for (final quality in const [84, 74, 64, 54, 44, 34, 24, 12]) {
    final out = img.encodeJpg(i, quality: quality);
    if (out.length <= MeshProfilePart.maxBytes * (MeshProfilePart.maxParts - 1)) return out;
  }
  return null;
}

/// [i] is square and [faceSize] wide.
Future<Uint8List?> cutFace(ui.Image i) async {
  final d = await i.toByteData();
  return d == null || i.width != faceSize || i.height != faceSize ? null : packFace(d.buffer.asUint8List());
}

/// Reads a picture from someone else in Dart, not with the phone's own image
/// code, which has been used before to break into phones with a bad picture.
Future<ui.Image?> openFace(Uint8List jpeg) async {
  try {
    final d = img.JpegDecoder();
    final info = d.startDecode(jpeg);
    if (info == null || info.width > 512 || info.height > 512) return null;
    final i = d.decode(jpeg)!.convert(numChannels: 4);
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(i.toUint8List(), i.width, i.height, ui.PixelFormat.rgba8888, done.complete);
    return await done.future;
  } catch (_) {
    return null;
  }
}

/// [setup] comes once, after the name: a PIN, a face or finger, and a recovery key.
/// [linking] is a new device that waits for the main phone.
/// [arriving] is a new phone that takes over from an old one, and [arrived]
/// comes once after that. [leaving] is the old one.
enum Stage { loading, welcome, linking, arriving, arrived, leaving, setup, locked, ready }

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

  /// The phone's face or fingerprint check. Null if it has none.
  MeshBiometrics? biometrics;

  /// Null where the app keeps running by itself.
  bool? wakes;

  Future<void> setWakes(bool on) async {
    await mesh.setWakes(on);
    wakes = on;
    notifyListeners();
  }

  /// Whether the account file of an old phone came back with this phone's backup.
  bool foundBackup = false;

  /// Just came back with a recovery key. That key is used up now.
  bool isRecovered = false;

  /// People who have to be added again after a recovery.
  List<String> lost = [];

  /// Contacts who say they moved to another phone, until the person confirms it.
  final Set<int> _moved = {};

  /// Seconds out of sight before the app locks. Below 0 is never.
  int lockAfter = 60;
  DateTime? _leftAt;
  Timer? _leaving;

  /// A photo or file picker is open, which looks like leaving.
  bool isPicking = false;

  /// Whether the first relay was set, so that taking it out again lasts.
  bool _hasRelay = false;

  /// `system`, `light` or `dark`. Kept with the chats.
  String look = 'system';

  /// Safety numbers compared face to face, by contact. A changed number no
  /// longer matches, so the person shows as not checked again.
  final Map<int, String> _checked = {};

  /// This person's own.
  Profile me = Profile();
  final Map<int, Profile> _profiles = {};

  /// Opened pictures by contact, with 0 for this person.
  final Map<int, ui.Image> _faces = {};

  /// Which revision of [me] each contact was sent, and the messages not yet received.
  final Map<int, (int, Set<String>)> _told = {};

  /// Pieces of a new profile by contact: its revision, and the pieces by number.
  final Map<int, (int, Map<int, Uint8List>)> _pieces = {};

  /// Changes that came before the message they are about.
  final _early = <MeshEvent>[];

  /// This person's other devices.
  List<MeshDevice> devices = [];

  /// Whether this one is being added to another phone's account.
  bool isLinking = false;

  /// New devices that still have to get the old chats.
  final _owed = <int>{};

  /// The file with the old chats, on its way to this new device.
  String? _history;

  bool get isLinked => status?.isLinked ?? false;

  /// The code of the language voice notes are written out in. Null while that is off.
  String? language;

  /// Write out every voice note as it arrives, not only when asked.
  bool isWritingAll = false;

  /// Voice notes being written out now.
  final writing = <Msg>{};
  Future<void> _writer = Future.value();

  /// The contact that is this person's own AI tool, if there is one.
  int? tool;

  static String _packOf(String code) => languages.firstWhere((l) => l.$3 == code).$4;

  /// Fetches what is missing for [code]. [onPart] gets how much is done, from 0 to 1.
  Future<void> setLanguage(String? code, void Function(double) onPart) async {
    if (code == null) {
      await _do(() async => language = null);
      return Phone.on.dropWords();
    }
    final old = language == null ? null : _packOf(language!);
    final need = [
      for (final f in [speechFinder, _packOf(code)])
        if (!await Phone.on.hasWords(f)) f,
    ];
    final all = need.fold(0, (n, f) => n + packs[f]!.$1);
    // One language at a time, because each takes this much room.
    if (need.isNotEmpty && old != null && old != _packOf(code)) await Phone.on.dropWords();
    var got = 0;
    for (final f in {if (need.isNotEmpty) speechFinder, ...need}) {
      if (!await Phone.on.hasWords(f)) await Phone.on.getWords(f, (n) => onPart((got += n) / all));
    }
    await _do(() async => language = code);
  }

  Future<void> setWritingAll(bool on) => _do(() async => isWritingAll = on);

  /// Turns a voice note into text on this phone. Passes errors on.
  Future<void> writeOut(Msg m) {
    final stored = m.file?.stored, code = language;
    if (stored == null || code == null || writing.contains(m)) return Future.value();
    writing.add(m);
    notifyListeners();
    // One at a time: each takes much memory.
    final done = _writer.then((_) async {
      try {
        final data = await file(stored);
        if (data == null) return;
        final said = await mesh.writeOut(
          data,
          model: await Phone.on.wordsPath(_packOf(code)),
          vad: await Phone.on.wordsPath(speechFinder),
          language: code,
        );
        // It may have been locked, deleted or disappeared meanwhile.
        if (!_chats.values.any((c) => c.messages.contains(m)) || m.deleted) return;
        await _do(() async => m.words = said.trim());
      } finally {
        writing.remove(m);
        notifyListeners();
      }
    });
    _writer = done.catchError((Object _) {});
    return done;
  }

  // The person's own AI tool. It is a contact like any other, with its own
  // keys, and gets copies of the chats shared with it.

  Future<void> setTool(int? contact) => _do(() async {
    tool = contact;
    for (final c in _chats.values) {
      if (c.isShared) await _stopSharing(c);
    }
  });

  /// Chats that may be shared. Hidden ones may not.
  List<Chat> get shareable => chats.where((c) => c.contact != tool || c.isGroup).toList();

  Future<void> setShared(Chat c, bool on) => _do(() async {
    if (!on) return _stopSharing(c);
    if (tool == null || isLinked || c.isHidden) return;
    // First, so that nothing is shared that the other person was not told of.
    await _say(c, 'I now share new messages of this chat with my own AI tool.');
    c.isShared = true;
  });

  Future<void> _stopSharing(Chat c) async {
    c.isShared = false;
    await _say(c, 'I stopped sharing this chat with my AI tool.');
  }

  Future<void> _say(Chat c, String text) async {
    final id = c.isGroup ? await mesh.sendToGroup(c.group!, text) : await mesh.send(c.contact!, text);
    _add(c, Msg(id, from: null, text: text, at: DateTime.now()));
  }

  static const _copyStart = '{"chat":';

  /// Disappearing messages and files stay out.
  Future<void> _copy(Chat c, Msg m) async {
    if (!c.isShared || c.isHidden || tool == null || isLinked || m.vanish != null || m.text.isEmpty) return;
    String pack(String text) => jsonEncode({
      'chat': titleOf(c),
      'from': m.isMine ? 'the owner' : nameOf(m.from),
      'text': text,
      'at': m.at.millisecondsSinceEpoch ~/ 1000,
    });
    var text = m.text, out = pack(text);
    while (utf8.encode(out).length > 2400 && text.isNotEmpty) {
      text = String.fromCharCodes(text.runes.take(text.runes.length * 4 ~/ 5));
      out = pack('$text…');
    }
    try {
      await mesh.send(tool!, out);
    } on MeshException {
      // The chat itself matters more than the copy.
    }
  }

  /// Usernames, and who asked to chat through one.
  MeshNames names = const MeshNames();
  final _nameNews = StreamController<MeshNameEvent>.broadcast();
  Stream<MeshNameEvent> get nameNews => _nameNews.stream;

  /// The server for usernames. Tests set their own.
  static String nameServer = homeNames;

  Future<void> _startNames() async {
    final country = ui.PlatformDispatcher.instance.locale.countryCode;
    final relay = status?.relay;
    // A private server has its own usernames, and [homeNames] hears nothing.
    final server = relay == null
        ? ''
        : isPrivate
        ? '$relay/names'
        : nameServer;
    await mesh.setNameServer(server.isEmpty || namesOffIn.contains(country) ? null : server);
    names = await mesh.names();
  }

  Future<void> _nameEvent(MeshNameEvent e) async {
    names = await mesh.names();
    if (e.what == 'accepted') await _people();
    if (e.what == 'lost') problem = '@${e.name} is no longer yours. Someone else has it on this server.';
    if (e.what == 'wrong') problem = 'Someone may be pretending to be @${e.name}. See Settings, Username.';
    _nameNews.add(e);
  }

  Future<void> askByName(String text) => _do(() async {
    await mesh.askByName(text);
    names = await mesh.names();
  });

  Future<Chat> acceptName(MeshNameRequest r) async {
    late int contact;
    await _do(() async {
      try {
        contact = await mesh.acceptName(r.id);
      } finally {
        names = await mesh.names();
      }
      await _people();
    });
    return chatWith(contact: contact);
  }

  Future<void> declineName(MeshNameRequest r) => _do(() async {
    await mesh.declineName(r.id);
    names = await mesh.names();
  });

  Future<void> setTor(bool on) => _do(() async {
    await mesh.setTor(on);
    status = await mesh.status();
  });

  /// Calls for help going on nearby.
  List<MeshHelp> _helps = [];

  /// Calls already answered or closed. Kept while locked too.
  final _helpSeen = <String>{};

  /// Whether calls from others cover the screen. They are passed on either way.
  bool isHelpOn = true;

  MeshHelp? get myHelp => _helps.where((h) => h.isMine).firstOrNull;
  MeshHelp? get newHelp => isHelpOn ? _helps.where((h) => !h.isMine && !_helpSeen.contains(h.id)).firstOrNull : null;

  Future<void> callForHelp(int reason, String place) async {
    _helps = await mesh.callForHelp(reason, name: status?.name ?? '', place: place);
    notifyListeners();
  }

  Future<void> endHelp() async {
    _helps = await mesh.endHelp();
    notifyListeners();
  }

  Future<void> answerHelp(MeshHelp h, bool isComing) async {
    _helpSeen.add(h.id);
    notifyListeners();
    if (isComing) _helps = await mesh.comeToHelp(h.id, name: status?.name ?? '');
  }

  Future<void> setHelpOn(bool on) => _do(() async => isHelpOn = on);

  Profile? profileOf(int? contact) => _profiles[contact];
  ui.Image? faceOf(int? contact) => _faces[contact];
  ui.Image? get myFace => _faces[0];

  Chat? _open;
  StreamSubscription<MeshEvent>? _events;
  Timer? _timer;
  Future<void> _work = Future.value();
  final Map<int, Future<Uint8List?>> _files = {};

  bool get isOnline => status?.isOnline == true && status?.relay != null;

  /// Not [homeRelay], but a server that the person chose.
  bool get isPrivate => status?.relay != null && status!.relay != homeRelay;

  /// Chosen on the first screen, for when the account is there.
  String? _first;
  String? get firstServer => _first;
  void setFirstServer(String? url) {
    _first = url;
    notifyListeners();
  }

  bool isNearby(int contact) => status?.nearby.contains(contact) ?? false;

  bool hasMoved(int? contact) => _moved.contains(contact);

  Future<void> trustMove(int contact) => _do(() async {
    _moved.remove(contact);
    await _share({'trusted': contact});
  });

  /// Someone added earlier under the same name, whose key is another one.
  MeshContact? twinOf(int? contact) {
    final name = contacts[contact]?.name.trim().toLowerCase();
    if (name == null || isChecked(contact)) return null;
    return contacts.values.where((c) => c.id < contact! && c.name.trim().toLowerCase() == name).firstOrNull;
  }

  bool isChecked(int? contact) =>
      contact != null && !_moved.contains(contact) && _checked[contact] != null && _checked[contact] == contacts[contact]?.safetyNumber;

  Future<void> setChecked(int contact, bool on) => _do(() async {
    final number = contacts[contact]?.safetyNumber;
    on && number != null ? _checked[contact] = number : _checked.remove(contact);
    await _share({'checked': contact, 'number': on ? number : null});
  });

  /// The hidden list is open. Closes when the app is left.
  bool isShowingHidden = false;

  List<Chat> get chats => _list(false);
  List<Chat> get hiddenChats => isShowingHidden ? _list(true) : [];

  /// Contacts to offer in lists. Leaves out the hidden ones.
  List<MeshContact> get people => contacts.values.where((c) => !(_chats['c${c.id}']?.isHidden ?? false)).toList();

  Future<void> setHidden(Chat c, bool on) => _do(() async {
    c.isHidden = on;
    if (on && c.isShared) await _stopSharing(c);
    await _share({'chat': c.key, 'hidden': on});
  });

  Future<void> setPinned(Chat c, bool on) => _do(() async {
    c.isPinned = on;
    await _share({'chat': c.key, 'pinned': on});
  });

  void showHidden(bool on) {
    if (isShowingHidden == on) return;
    isShowingHidden = on;
    notifyListeners();
  }

  /// Checks a face or finger, if that is on.
  Future<bool> checkFace(String title) async {
    if (!(biometrics?.isOn ?? false)) return false;
    try {
      return await checkPin(await mesh.biometricPin(title: title, cancel: 'Use PIN')) == null;
    } on MeshException {
      return false;
    }
  }

  List<Chat> _list(bool hidden) {
    DateTime when(Chat c) => c.last?.at ?? DateTime(1970);
    return _chats.values
        .where((c) => c.isHidden == hidden && (c.isGroup ? groups.containsKey(c.group) : contacts.containsKey(c.contact)))
        .toList()
      ..sort((a, b) => a.isPinned != b.isPinned ? (a.isPinned ? -1 : 1) : when(b).compareTo(when(a)));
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
    if (all.isEmpty) return MsgState.waiting;
    if (m.delivered.containsAll(all)) return MsgState.delivered;
    return all.every((c) => m.sent.contains(c) || m.delivered.contains(c)) ? MsgState.sent : MsgState.waiting;
  }

  // Starting and locking.

  Future<void> begin() async {
    Phone.on.tidy().ignore();
    if (!await mesh.isSetUp()) {
      foundBackup = await mesh.hasBackup();
      return _go(Stage.welcome);
    }
    await start('');
  }

  Future<void> start(String name) async {
    problem = null;
    try {
      await mesh.askPermissions();
      final isNew = !await mesh.isSetUp();
      await mesh.start(name);
      await _enter(isNew ? Stage.setup : Stage.ready);
    } on MeshException catch (e) {
      problem = e.code;
      notifyListeners();
    }
  }

  /// Takes over the account that [words] open. Passes errors on.
  Future<void> recover(String words, Uint8List? file) async {
    // First, because after the next step this phone is the account.
    if (!await mesh.askPermissions()) throw const MeshException('NoPermission');
    try {
      await mesh.recover(words, file);
    } on MeshException catch (e) {
      // An earlier try got this far and then could not start.
      if (e.code != 'AlreadySetUp') rethrow;
    }
    await mesh.start('');
    isRecovered = true;
    await _enter(Stage.setup);
  }

  // Several devices.

  /// On a new device: makes it ready to be added to another phone.
  Future<void> startLinking(String name) async {
    isLinking = true;
    await start(name);
    if (stage == Stage.welcome) isLinking = false;
  }

  // Moving to another phone.

  /// On a new phone: makes it ready to take over from the old one.
  bool isArriving = false;

  /// Seconds since the move last got further, while the app was open.
  int _stillFor = 0;
  (MeshMoveStep, int, int)? _moveMark;
  Timer? _moveTimer;
  bool get isMoveSlow => _stillFor > 60;

  Future<void> startArriving() async {
    isArriving = true;
    await start('');
    if (stage == Stage.welcome) isArriving = false;
  }

  Future<void> scanOld(String code) async {
    await mesh.moveScan(code);
    _watchMove();
    await _lookAtMove();
  }

  /// On the old phone. Returns the code that the new one has to scan.
  Future<String> moveOut(String pin, String code) async {
    await _work;
    final answer = await mesh.moveOut(pin, code);
    _watchMove();
    return answer;
  }

  /// Passes `TooLate` on.
  Future<void> cancelMove() async {
    try {
      await mesh.moveCancel();
    } finally {
      await _lookAtMove();
    }
  }

  void _watchMove() {
    _stillFor = 0;
    _moveMark = null;
    mesh.stayAwake(true).ignore();
    _moveTimer ??= Timer.periodic(const Duration(seconds: 1), (_) => _lookAtMove());
  }

  void _endMove() {
    _moveTimer?.cancel();
    _moveTimer = null;
    mesh.stayAwake(false).ignore();
  }

  Future<void> _lookAtMove() async {
    try {
      status = await mesh.status();
    } on MeshException {
      return _tick();
    }
    if (_moveTimer == null) return;
    final m = status!.move;
    if (m == null) {
      _endMove();
      if (isArriving) return _arrive();
      // Called off, or the code ran out.
      if (stage == Stage.leaving) return _enter();
    } else {
      final mark = (m.step, m.done, m.waiting);
      mark == _moveMark ? _stillFor++ : _stillFor = 0;
      _moveMark = mark;
      if (m.step == MeshMoveStep.ready && stage != Stage.leaving) {
        _go(Stage.leaving);
        _give().ignore();
      }
    }
    notifyListeners();
  }

  /// Hands everything to the new phone.
  Future<void> _give() async {
    try {
      await _work;
      await save();
      final files = {
        for (final c in _chats.values)
          for (final m in c.messages)
            if (m.file?.stored case final int n) n: m.file!.size,
      };
      final also = await mesh.moveBegin(files.values.fold(0, (a, b) => a + b));
      for (final n in {...files.keys, ...also}) {
        // So that not all of it is in memory at once.
        while (((await mesh.status()).move?.waiting ?? 0) > 12 << 20) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
        }
        final data = await mesh.openFile(n);
        if (data != null) await mesh.moveFile(n, data);
      }
      await mesh.moveFinish();
    } on MeshException catch (e) {
      // Called off meanwhile, here or there. Anything else must not hang.
      if (e.code == 'NotMoving') return;
      problem = e.code;
      await cancelMove();
    }
  }

  Future<void> _arrive() async {
    isArriving = false;
    _timer?.cancel();
    _timer = null;
    await _enter(Stage.arrived);
    // Language files stay behind. They can be fetched again.
    if (language != null && !await Phone.on.hasWords(_packOf(language!))) await _do(() async => language = null);
  }

  Future<void> finishLink(String code) => _do(() async {
    await mesh.finishLink(code);
    // The code may have brought the server of the main phone.
    status = await mesh.status();
    await _startNames();
    devices = await mesh.devices();
  });

  /// On the main phone. Returns the code that the new device has to scan.
  Future<String> linkDevice(String code) async {
    late String answer;
    await _do(() async {
      final before = {for (final d in await mesh.devices()) d.id};
      answer = await mesh.linkDevice(code);
      devices = await mesh.devices();
      _owed.addAll(devices.map((d) => d.id).where((d) => !before.contains(d)));
      // The new one has no profile yet.
      _told.remove(0);
      await _tell();
    });
    return answer;
  }

  Future<void> unlink(MeshDevice d) => _do(() async {
    await mesh.unlink(d.id);
    _owed.remove(d.id);
    devices = await mesh.devices();
  });

  /// Tells this person's other devices about a setting of a chat.
  Future<void> _share(Map<String, Object?> what) async {
    if (devices.isNotEmpty) await mesh.share(jsonEncode(what));
  }

  void _shared(Map<String, dynamic> j) {
    if (j['trusted'] case final int contact) _moved.remove(contact);
    if (j['checked'] case final int contact) {
      final number = j['number'] as String?;
      number == null ? _checked.remove(contact) : _checked[contact] = number;
    }
    final key = j['chat'] as String?;
    if (key == null) return;
    final c = key.startsWith('g') ? chatWith(group: key.substring(1)) : chatWith(contact: int.parse(key.substring(1)));
    if (j.containsKey('hidden')) c.isHidden = j['hidden'] == true;
    if (j.containsKey('pinned')) c.isPinned = j['pinned'] == true;
    if (j.containsKey('vanish')) c.vanish = j['vanish'] == null ? null : Duration(seconds: j['vanish'] as int);
    if (j['seen'] case final String id) _seenElsewhere(c, c.find(id));
  }

  /// Everything up to [m] was read on another device.
  void _seenElsewhere(Chat c, Msg? m) {
    if (m == null) return;
    c.unread = c.messages.where((o) => !o.isMine && o.at.isAfter(m.at)).length.clamp(0, c.unread);
    for (final o in c.messages.where((o) => !o.isMine && o.vanish != null && !o.at.isAfter(m.at))) {
      o.goesAt ??= DateTime.now().add(o.vanish!);
    }
  }

  /// Gives new devices the old chats, once they have been in touch.
  Future<void> _giveHistory() async {
    if (_owed.isEmpty || !isOnline) return;
    devices = await mesh.devices();
    final chats = jsonEncode({
      'checked': {for (final c in _checked.entries) '${c.key}': c.value},
      if (_moved.isNotEmpty) 'moved': _moved.toList(),
      if (_profiles.isNotEmpty) 'profiles': {for (final p in _profiles.entries) '${p.key}': p.value.toJson()},
      'chats': [for (final c in _chats.values) c.toJson()],
    });
    for (final d in devices.where((d) => d.isReady && _owed.contains(d.id)).toList()) {
      await mesh.sendHistory(d.id, chats);
      _owed.remove(d.id);
    }
    _owed.retainWhere((id) => devices.any((d) => d.id == id));
  }

  /// Puts the main phone's chats under what has arrived here since.
  void _takeHistory(Map<String, dynamic> j) {
    for (final c in ((j['checked'] as Map<String, dynamic>?) ?? {}).entries) {
      _checked.putIfAbsent(int.parse(c.key), () => c.value as String);
    }
    _moved.addAll([...?(j['moved'] as List?)?.cast<int>()]);
    for (final p in ((j['profiles'] as Map<String, dynamic>?) ?? {}).entries) {
      final who = int.parse(p.key), old = Profile.from(p.value as Map<String, dynamic>);
      if (old.revision > (_profiles[who]?.revision ?? 0)) _profiles[who] = old;
    }
    for (final raw in j['chats'] as List) {
      final old = Chat.from(raw as Map<String, dynamic>);
      final c = chatWith(contact: old.contact, group: old.group)
        ..vanish = old.vanish
        ..isHidden = old.isHidden;
      for (final m in old.messages.where((m) => !c.messages.any((o) => o.id == m.id && o.from == m.from))) {
        m.file
          ?..stored = null
          ..isElsewhere = true;
        c.messages.add(m);
      }
      c.messages.sort((a, b) => a.at.compareTo(b.at));
    }
    _openFaces();
  }

  void finishSetup() {
    isRecovered = false;
    _go(Stage.ready);
  }

  Future<void> _enter([Stage next = Stage.ready]) async {
    status = await mesh.status();
    biometrics = await mesh.biometrics();
    wakes = await mesh.wakes();
    _timer ??= Timer.periodic(const Duration(seconds: 3), (_) => _tick());
    if (status!.move case MeshMove(step: MeshMoveStep.last || MeshMoveStep.sent, :final isOld)) {
      // After a restart. There is no account here to show, and only waiting helps.
      isArriving = !isOld;
      _watchMove();
      return _go(isOld ? Stage.leaving : Stage.arriving);
    }
    if (status!.isLocked) return _go(Stage.locked);
    _forget();
    final saved = await mesh.loadChats();
    if (saved.isNotEmpty) {
      final j = jsonDecode(saved) as Map<String, dynamic>;
      look = j['look'] as String;
      lockAfter = j['lock_after'] as int? ?? 60;
      _hasRelay = j['has_relay'] == true;
      isHelpOn = j['help'] != false;
      isLinking = j['linking'] == true;
      // It was cut off half way, and the old phone still has everything.
      if (j['arriving'] == true && !isArriving) return wipe();
      language = j['language'] as String?;
      isWritingAll = j['write_all'] == true;
      tool = j['tool'] as int?;
      _owed.addAll([...?(j['owed'] as List?)?.cast<int>()]);
      _history = j['history'] as String?;
      lost = [...?(j['lost'] as List?)?.cast<String>()];
      _moved.addAll([...?(j['moved'] as List?)?.cast<int>()]);
      for (final c in ((j['checked'] as Map<String, dynamic>?) ?? {}).entries) {
        _checked[int.parse(c.key)] = c.value as String;
      }
      if (j['me'] != null) me = Profile.from(j['me'] as Map<String, dynamic>);
      for (final p in ((j['profiles'] as Map<String, dynamic>?) ?? {}).entries) {
        _profiles[int.parse(p.key)] = Profile.from(p.value as Map<String, dynamic>);
      }
      for (final t in ((j['told'] as Map<String, dynamic>?) ?? {}).entries) {
        final [int revision, ...ids] = t.value as List;
        _told[int.parse(t.key)] = (revision, {...ids.cast<String>()});
      }
      for (final p in ((j['pieces'] as Map<String, dynamic>?) ?? {}).entries) {
        final [int revision, Map<String, dynamic> parts] = p.value as List;
        _pieces[int.parse(p.key)] = (revision, {for (final q in parts.entries) int.parse(q.key): base64Decode(q.value as String)});
      }
      for (final c in j['chats'] as List) {
        final chat = Chat.from(c as Map<String, dynamic>);
        _chats[chat.key] = chat;
      }
    }
    if (_first != null || (!_hasRelay && status!.relay == null)) {
      await mesh.setRelay(_first ?? homeRelay);
      _first = null;
      status = await mesh.status();
    }
    if (!hasTor && status!.isTorOn) {
      await mesh.setTor(false);
      status = await mesh.status();
    }
    _hasRelay = true;
    await _startNames();
    devices = await mesh.devices();
    await _people();
    _openFaces();
    if (isLinking || isArriving) await save();
    _go(
      isLinking
          ? Stage.linking
          : isArriving
          ? Stage.arriving
          : next,
    );
    // Subscribing afresh each time replays whatever was not acknowledged.
    late final StreamSubscription<MeshEvent> mine;
    mine = _events = mesh.events().listen(
      (e) => _queue(() async {
        if (_events != mine) return;
        await _apply(e);
        // With a person, their chat goes, and it has to be gone from the disk too.
        if (e.id > 0 || e is MeshPeopleChanged) await save();
        if (e.id > 0) await mesh.acknowledge(e);
        notifyListeners();
      }),
    );
  }

  void _forget() {
    _events?.cancel();
    _events = null;
    _open = null;
    isShowingHidden = false;
    _chats.clear();
    _checked.clear();
    _moved.clear();
    lost = [];
    _files.clear();
    me = Profile();
    _profiles.clear();
    _faces.clear();
    _told.clear();
    _pieces.clear();
    _early.clear();
    _owed.clear();
    _history = null;
    language = null;
    isWritingAll = false;
    tool = null;
    devices = [];
    contacts = {};
    groups = {};
  }

  Future<void> lock() async {
    await _work;
    if (status?.move != null) await cancelMove();
    await mesh.lock();
    _forget();
    _leftAt = null;
    _leaving?.cancel();
    _go(Stage.locked);
  }

  /// Returns what went wrong, if anything.
  Future<String?> unlock(String pin) async {
    try {
      await mesh.unlock(pin);
    } on MeshException catch (e) {
      status = await mesh.status();
      return e.code == 'Wait' ? 'Too many tries' : 'Wrong PIN';
    }
    await _enter();
    return null;
  }

  /// Whether the PIN is right. Otherwise what to tell the person.
  Future<String?> checkPin(String pin) async {
    try {
      await mesh.checkPin(pin);
      return null;
    } on MeshException catch (e) {
      return e.code == 'Wait' ? 'Too many tries. Wait a little.' : 'Wrong PIN';
    }
  }

  // Face and fingerprint.

  /// Returns what went wrong, or an empty text if the person only stepped back.
  Future<String?> unlockWithFace() async {
    final String pin;
    try {
      pin = await mesh.biometricPin(title: 'Open your chats', cancel: 'Use PIN');
    } on MeshException catch (e) {
      biometrics = await mesh.biometrics();
      notifyListeners();
      return switch (e.code) {
        'Changed' => 'A face or finger was added to this phone, so only your PIN opens the app now.',
        'TooMany' => 'Too many tries. Use your PIN.',
        _ => '',
      };
    }
    return unlock(pin);
  }

  /// True if it is on now. [pin] has to be the right one.
  Future<bool> turnOnFace(String pin) async {
    try {
      await mesh.saveBiometric(pin, title: 'Turn on ${biometrics!.name}', cancel: 'Cancel');
    } on MeshException {
      // Stays off.
    }
    biometrics = await mesh.biometrics();
    notifyListeners();
    return biometrics?.isOn ?? false;
  }

  Future<void> turnOffFace() async {
    await mesh.clearBiometric();
    biometrics = await mesh.biometrics();
    notifyListeners();
  }

  // Locking by itself.

  Duration get _patience => Duration(seconds: lockAfter < 0 || !isPicking ? lockAfter : lockAfter.clamp(300, 1 << 20));

  void left() {
    if (!isPicking) showHidden(false);
    if (stage != Stage.ready || lockAfter < 0 || !(status?.hasPin ?? false)) return;
    _leftAt ??= DateTime.now();
    _leaving?.cancel();
    // Android keeps the app going. An iPhone stops it, and then [returned] does this.
    _leaving = Timer(_patience, returned);
  }

  Future<void> returned() async {
    _leaving?.cancel();
    final since = _leftAt;
    _leftAt = null;
    if (since != null && stage == Stage.ready && DateTime.now().difference(since) >= _patience) await lock();
  }

  Future<void> setLockAfter(int seconds) => _do(() async => lockAfter = seconds);

  // The recovery key.

  Future<void> keepRecovery(String words) async {
    await mesh.keepRecovery(words);
    status = await mesh.status();
    notifyListeners();
  }

  Future<bool> exportBackup() => _picking(mesh.exportBackup);
  Future<Uint8List?> pickBackup() => _picking(mesh.pickBackup);

  Future<T> _picking<T>(Future<T> Function() job) async {
    isPicking = true;
    try {
      return await job();
    } finally {
      isPicking = false;
    }
  }

  Future<void> forgetLost() => _do(() async => lost = []);

  /// Reads the contacts again, for what changes without an event.
  Future<void> refresh() => _queue(() async {
    await _people();
    notifyListeners();
  });

  Future<void> wipe() async {
    await mesh.wipe();
    _startOver();
  }

  void _startOver() {
    _forget();
    isLinking = isArriving = false;
    _endMove();
    _timer?.cancel();
    _timer = null;
    status = null;
    biometrics = null;
    names = const MeshNames();
    foundBackup = isRecovered = false;
    lockAfter = 60;
    _hasRelay = false;
    isHelpOn = true;
    _helps = [];
    _helpSeen.clear();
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

  Future<void> save() => mesh.saveChats(
    jsonEncode({
      'look': look,
      'lock_after': lockAfter,
      if (_hasRelay) 'has_relay': true,
      if (!isHelpOn) 'help': false,
      if (isLinking) 'linking': true,
      if (isArriving) 'arriving': true,
      'language': ?language,
      if (isWritingAll) 'write_all': true,
      'tool': ?tool,
      if (_owed.isNotEmpty) 'owed': _owed.toList(),
      'history': ?_history,
      if (lost.isNotEmpty) 'lost': lost,
      if (_moved.isNotEmpty) 'moved': _moved.toList(),
      'checked': {for (final c in _checked.entries) '${c.key}': c.value},
      if (me.revision > 0) 'me': me.toJson(),
      if (_profiles.isNotEmpty) 'profiles': {for (final p in _profiles.entries) '${p.key}': p.value.toJson()},
      if (_told.isNotEmpty)
        'told': {
          for (final t in _told.entries) '${t.key}': [t.value.$1, ...t.value.$2],
        },
      if (_pieces.isNotEmpty)
        'pieces': {
          for (final p in _pieces.entries)
            '${p.key}': [
              p.value.$1,
              {for (final q in p.value.$2.entries) '${q.key}': base64Encode(q.value)},
            ],
        },
      'chats': [for (final c in _chats.values) c.toJson()],
    }),
  );

  Future<void> _people() async {
    final was = {for (final c in contacts.keys) 'c$c', for (final g in groups.keys) 'g$g'};
    contacts = {for (final c in await mesh.contacts()) c.id: c};
    groups = {for (final g in await mesh.groups()) g.id: g};
    // Removed, maybe on another device of this person.
    for (final key in was.where(
      (k) => k[0] == 'c' ? !contacts.containsKey(int.parse(k.substring(1))) : !groups.containsKey(k.substring(1)),
    )) {
      _dropChat(key);
    }
    for (final c in contacts.keys) {
      chatWith(contact: c);
    }
    for (final g in groups.keys) {
      chatWith(group: g);
    }
    await _tell();
  }

  /// Sends [me] to every contact who has not got it, and to this person's other
  /// devices as contact 0. Only the main phone tells contacts, so that they
  /// do not get it twice.
  Future<void> _tell() async {
    if (me.revision == 0) return;
    final to = [if (devices.isNotEmpty) 0, if (!isLinked) ...contacts.keys];
    final all = me.picture ?? Uint8List(0);
    const size = MeshProfilePart.maxBytes;
    final of = all.isEmpty ? 1 : (all.length / size).ceil();
    for (final c in to.where((c) => _told[c]?.$1 != me.revision)) {
      final ids = <String>{};
      for (var part = 0; part < of; part++) {
        final to = (part + 1) * size;
        final piece = Uint8List.sublistView(all, part * size, to < all.length ? to : all.length);
        ids.add(await mesh.sendProfilePart(c, revision: me.revision, part: part, of: of, bio: me.bio, picture: piece));
      }
      _told[c] = (me.revision, c == 0 ? {} : ids);
    }
  }

  /// [picture] comes from [packFace]. Null takes it away.
  Future<void> setProfile(String bio, Uint8List? picture) => _do(() async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    me = Profile(revision: now > me.revision ? now : me.revision + 1, bio: bio, picture: picture);
    await _openFace(0, me);
    await _tell();
  });

  Future<void> _openFace(int who, Profile p) async {
    final face = p.picture == null ? null : await openFace(p.picture!);
    // It may have changed or been locked meanwhile.
    if ((who == 0 ? me : _profiles[who]) != p) return;
    face == null ? _faces.remove(who) : _faces[who] = face;
    notifyListeners();
  }

  /// One after another, so that the first screen does not wait for them.
  Future<void> _openFaces() async {
    for (final (who, p) in [(0, me), for (final p in _profiles.entries) (p.key, p.value)]) {
      if (p.picture != null) await _openFace(who, p);
    }
  }

  Future<void> _gotPiece(MeshProfilePart e) async {
    final isMine = e.contact == 0;
    if (!isMine && !contacts.containsKey(e.contact)) return;
    if (e.revision <= (isMine ? me.revision : _profiles[e.contact]?.revision ?? 0)) return;
    final before = _pieces[e.contact];
    if (before != null && before.$1 > e.revision) return;
    final parts = before?.$1 == e.revision ? before!.$2 : <int, Uint8List>{};
    parts[e.part] = e.picture;
    _pieces[e.contact] = (e.revision, parts);
    if (!Iterable.generate(e.of).every(parts.containsKey)) return;
    _pieces.remove(e.contact);
    final all = Uint8List.fromList([for (var i = 0; i < e.of; i++) ...parts[i]!]);
    final p = Profile(
      revision: e.revision,
      bio: e.bio.replaceAll(RegExp(r'\s+'), ' ').trim(),
      picture: all.isEmpty ? null : all,
      warnings: e.warnings,
    );
    if (isMine) {
      me = p;
      // All of this person's devices got it from the one it was made on.
      _told[0] = (p.revision, {});
      await _tell();
    } else {
      _profiles[e.contact] = p;
    }
    _openFace(e.contact, p).ignore();
  }

  Future<void> _tick() async {
    try {
      status = await mesh.status();
      // Asked for and not waited for, because nothing tells of it while locked.
      _helps = await mesh.helps();
      if (stage == Stage.ready && !status!.isLocked) {
        await sweep(DateTime.now());
        if (_owed.isNotEmpty && isOnline) await _do(_giveHistory);
      }
      notifyListeners();
    } on MeshException {
      // Being wiped or stopped. Or taken off the account while locked, when no events come.
      if (stage != Stage.welcome && stage != Stage.loading && !await mesh.isSetUp()) {
        final moved = stage == Stage.leaving;
        _startOver();
        problem = moved ? 'Moved' : 'Unlinked';
        notifyListeners();
      }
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
      // What this person's main phone sent to their tool.
      case MeshMessage() when e.isMine && e.group == null && e.text.startsWith(_copyStart):
        return;
      case MeshMessage():
        if ((e.contact != 0 && !contacts.containsKey(e.contact)) || (e.group != null && !groups.containsKey(e.group))) await _people();
        final c = chatWith(contact: e.group == null ? e.contact : null, group: e.group);
        final from = e.isMine ? null : e.contact;
        if (c.messages.any((m) => m.id == e.messageId && m.from == from)) return;
        final f = e.file;
        final m =
            Msg(
                e.messageId,
                from: from,
                text: e.text,
                // A wrong clock on the other phone must not put it in the future.
                at: e.sentAt.isAfter(DateTime.now()) ? DateTime.now() : e.sentAt,
                replyTo: e.replyTo,
                file: f == null ? null : Attachment(f.id, f.name, f.mime, f.size, null),
                vanish: e.vanishAfter,
              )
              ..warnings = [...e.warnings]
              ..via = e.isMine ? null : e.via;
        final at = c.messages.lastIndexWhere((o) => !o.at.isAfter(m.at));
        c.messages.insert(at + 1, m);
        if (e.isMine) {
          if (m.vanish != null) m.goesAt = m.at.add(m.vanish!);
        } else {
          c.unread++;
          if (c == _open) await _seen(c);
        }
        await _copy(c, m);
        for (final x in [..._early]) {
          final about = switch (x) {
            MeshChange() => x.messageId,
            MeshSent() => x.messageId,
            MeshDelivered() => x.messageId,
            _ => '',
          };
          if (about == m.id && _early.remove(x)) await _apply(x);
        }
      case MeshChange():
        final c = chatWith(contact: e.group == null ? e.contact : null, group: e.group);
        final m = c.find(e.messageId);
        if (m == null) return _wait(e);
        final who = e.isMine ? 0 : e.contact;
        final isTheirs = e.isMine ? m.isMine : m.from == e.contact;
        switch (e.kind) {
          case MeshChangeKind.reaction:
            e.text.isEmpty ? m.reactions.remove(who) : m.reactions[who] = e.text;
          case MeshChangeKind.edit when isTheirs && !m.deleted:
            m
              ..text = e.text
              ..edited = true;
          case MeshChangeKind.delete when isTheirs:
            _erase(m);
          case MeshChangeKind.read when e.isMine:
            _seenElsewhere(c, m);
          case MeshChangeKind.read when m.isMine && !c.isGroup:
            for (final o in c.messages.where((o) => o.isMine && !o.at.isAfter(m.at) && !o.failed)) {
              o.read = true;
            }
          default:
        }
      case MeshFileReady() when e.fileId == _history:
        final data = await mesh.openFile(e.stored);
        if (data != null) _takeHistory(jsonDecode(utf8.decode(data)) as Map<String, dynamic>);
        _history = null;
        await mesh.deleteFile(e.stored);
      case MeshFileReady():
        for (final m in _chats.values.expand((c) => c.messages)) {
          if (m.file?.id == e.fileId && m.file!.stored == null) {
            m.file!
              ..stored = e.stored
              ..isElsewhere = false;
            m.warnings.addAll(e.warnings);
            if (isWritingAll && !m.isMine && voiceOf(m.file) != null) writeOut(m).ignore();
          }
        }
      case MeshSent():
        if (_mine(e.messageId) case final m?) {
          m.sent.add(e.contact);
        } else if (e.contact != tool) {
          _wait(e);
        }
      case MeshDelivered():
        if (_told[e.contact]?.$2.remove(e.messageId) ?? false) return;
        if (_mine(e.messageId) == null) return e.contact == tool ? null : _wait(e);
        _mine(e.messageId)
          ?..delivered.add(e.contact)
          ..via = e.via;
      case MeshExpired():
        if (_told[e.contact]?.$2.contains(e.messageId) ?? false) {
          _told.remove(e.contact);
          await _tell();
        }
        // Another device of theirs, or of one's own, may have heard better.
        if (_mine(e.messageId) case final m? when !m.delivered.contains(e.contact)) m.failed = true;
      case MeshProfilePart():
        await _gotPiece(e);
      case MeshLinked():
        isLinking = false;
        status = await mesh.status();
        devices = await mesh.devices();
        await _people();
        if (stage == Stage.linking) _go(Stage.setup);
      case MeshUnlinked():
        _startOver();
        problem = 'Unlinked';
      case MeshPeopleChanged():
        devices = await mesh.devices();
        await _people();
      case MeshShared():
        _shared(jsonDecode(e.data) as Map<String, dynamic>);
      case MeshHistory():
        _history = e.fileId;
      case MeshGroupChanged():
        await _people();
      case MeshRestored():
        _moved.add(e.contact);
        // Their new phone has never seen it.
        _told.remove(e.contact);
        await _people();
      case MeshLostContact():
        if (!lost.contains(e.name)) lost.add(e.name);
      case MeshUnreadable():
        problem = 'A message from ${nameOf(e.contact)} could not be read.';
      case MeshNameEvent():
        await _nameEvent(e);
      case MeshHelpChanged():
        _helps = await mesh.helps();
      case MeshNearby() || MeshRadioChanged() || MeshLockedMessage():
        status = await mesh.status();
    }
  }

  void _wait(MeshEvent e) {
    _early.add(e);
    if (_early.length > 300) _early.removeAt(0);
  }

  Msg? _mine(String id) => _chats.values.expand((c) => c.messages).where((m) => m.isMine && m.id == id).firstOrNull;

  void _erase(Msg m) {
    _dropFile(m);
    m
      ..text = ''
      ..words = null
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
    if (last == null) return;
    c.isGroup ? await _share({'chat': c.key, 'seen': last.id}) : await mesh.markRead(c.contact!, last.id);
  }

  void _add(Chat c, Msg m) {
    if (m.vanish != null) m.goesAt = m.at.add(m.vanish!);
    c.messages.add(m);
  }

  Future<void> send(Chat c, String text, {Msg? replyTo}) => _do(() async {
    final id = c.isGroup
        ? await mesh.sendToGroup(c.group!, text, replyTo: replyTo?.id, vanishAfter: c.vanish)
        : await mesh.send(c.contact!, text, replyTo: replyTo?.id, vanishAfter: c.vanish);
    final m = Msg(id, from: null, text: text, at: DateTime.now(), replyTo: replyTo?.id, vanish: c.vanish);
    _add(c, m);
    await _copy(c, m);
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

  Future<void> setVanish(Chat c, Duration? d) => _do(() async {
    c.vanish = d;
    await _share({'chat': c.key, 'vanish': d?.inSeconds});
  });
  Future<void> setLook(String l) => _do(() async => look = l);
  Future<void> setRelay(String? url) => _do(() async {
    await mesh.setRelay(url);
    status = await mesh.status();
    await _startNames();
  });

  Future<void> setPin(String pin, {bool decoy = false}) => _do(() async {
    await (decoy ? mesh.setDecoyPin(pin) : mesh.setPin(pin));
    status = await mesh.status();
    if (biometrics?.isOn ?? false) {
      // It holds the old PIN. And with a decoy, a forced face would open the real chats.
      await mesh.clearBiometric();
      if (!decoy) await turnOnFace(pin);
      biometrics = await mesh.biometrics();
    }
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
    await _people();
  });

  void _dropChat(String key) {
    final c = _chats.remove(key);
    if (c == null) return;
    c.messages.forEach(_dropFile);
    if (c.contact != null && c.contact == tool) {
      tool = null;
      for (final o in _chats.values) {
        o.isShared = false;
      }
    }
    _checked.remove(c.contact);
    _moved.remove(c.contact);
    for (final m in [_profiles, _faces, _told, _pieces]) {
      m.remove(c.contact);
    }
  }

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
    _moveTimer?.cancel();
    _timer?.cancel();
    _leaving?.cancel();
    _events?.cancel();
    super.dispose();
  }
}
