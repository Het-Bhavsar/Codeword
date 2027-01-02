/// Encrypted messages between phones: text over Bluetooth with no internet,
/// and text and files through a relay when there is some.
///
/// The Bluetooth code is this package's own Kotlin and Swift. The engine is
/// Rust. Both keep running when Flutter's screens do not, so this library only
/// sends commands and shows what happened.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

class MeshException implements Exception {
  const MeshException(this.code);

  /// For example `NoPermission`, `Damaged`, `BadCard`, `TooLong`, `Locked`,
  /// `WrongPin` or `Wait`.
  final String code;

  @override
  String toString() => 'MeshException($code)';
}

class MeshContact {
  const MeshContact(this.id, this.name, this.safetyNumber, {this.isQuantumSafe = false, this.isRecoverable = false});

  final int id;
  final String name;

  /// Whether a quantum computer could not read what is sent from now on. True
  /// once the two phones have been in touch.
  final bool isQuantumSafe;

  /// Whether this person comes back with a recovery key without swapping codes.
  final bool isRecoverable;

  /// Both people should see the same one. If not, someone swapped the cards.
  final String? safetyNumber;
}

class MeshGroup {
  const MeshGroup(this.id, this.name, {required this.isAdmin, required this.members, required this.strangers});

  final String id;
  final String name;
  final bool isAdmin;

  /// Contact ids, without this phone.
  final List<int> members;

  /// People in the group who are not contacts yet. They cannot read what this
  /// phone sends until the two swap cards, so the app should say so.
  final int strangers;
}

class MeshFileInfo {
  const MeshFileInfo(this.id, this.name, this.mime, this.size);

  /// Matches [MeshFileReady.fileId] once the contents have arrived.
  final String id;

  /// Chosen by the sender. Do not use it as a path.
  final String name;
  final String mime;
  final int size;
}

class MeshStatus {
  const MeshStatus({
    required this.links,
    required this.carrying,
    required this.isLocked,
    required this.hasPin,
    required this.relay,
    required this.isOnline,
    required this.nearby,
    this.hasRecovery = false,
    this.wait = Duration.zero,
    this.name = '',
    this.isLinked = false,
    this.isTorOn = false,
    this.isWoken = false,
    this.move,
  });

  /// The account is on its way to or from another phone.
  final MeshMove? move;

  /// Whether the relay can tell this phone of messages while the app is closed.
  final bool isWoken;

  /// Whether the relay is only asked through Tor.
  final bool isTorOn;

  /// Whether this device was added to the account of another phone, which alone
  /// can add people and devices.
  final bool isLinked;

  /// This person's own name. Empty while locked.
  final String name;

  final int links;
  final int carrying;
  final bool isLocked;
  final bool hasPin;

  /// Whether a recovery key was made and kept.
  final bool hasRecovery;
  final String? relay;

  /// Whether the phone has internet.
  final bool isOnline;

  /// Contacts connected over Bluetooth right now.
  final List<int> nearby;

  /// Until another PIN can be tried, after too many wrong ones.
  final Duration wait;
}

/// Another device of the same person.
enum MeshMoveStep {
  /// The code is on the screen, for the other phone to scan.
  shows,

  /// On the old phone: the new one is there, and [MeshBle.moveBegin] is next.
  ready,
  moving,

  /// No way back. It goes on by itself until it is done, also after a restart.
  last,

  /// The old phone gave everything away and waits for the new one's last word.
  sent,
}

/// How far a move to another phone is.
class MeshMove {
  const MeshMove(this.step, {required this.isOld, this.done = 0, this.total = 0, this.waiting = 0, this.isStuck = false});

  final MeshMoveStep step;
  final bool isOld;

  /// Bytes of files.
  final int done, total;

  /// Bytes in memory that have not left yet.
  final int waiting;

  /// It could not store something. Starting the app again helps once there is room.
  final bool isStuck;
}

class MeshDevice {
  const MeshDevice(this.id, this.name, {required this.isReady, required this.isMain});
  final int id;
  final String name;

  /// Has been in touch since it was linked.
  final bool isReady;
  final bool isMain;
}

/// Opening with a face or finger instead of typing the PIN.
class MeshBiometrics {
  const MeshBiometrics(this.name, {required this.isOn});

  /// What the phone calls it, such as Face ID.
  final String name;
  final bool isOn;
}

sealed class MeshEvent {
  const MeshEvent(this.id);

  /// Above 0 for events that are kept until [MeshBle.acknowledge].
  final int id;

  static MeshEvent? _parse(Map<String, dynamic> e) {
    final id = e['id'] as int;
    final contact = e['contact'] as int? ?? 0;
    final message = e['msg'] as String? ?? '';
    final file = e['file'];
    final via = MeshVia.values.asNameMap()[e['via']];
    List<String> warnings() => [for (final w in e['warnings'] as List) '${w['level']}: ${w['reason']} (${w['about']})'];
    return switch (e['type']) {
      'name' => MeshNameEvent(id, e['what'] as String, e['name'] as String? ?? '', isChanged: e['changed'] == true),
      'message' when e['text'] != null => MeshMessage(
        id,
        contact: contact,
        name: e['name'] as String,
        messageId: message,
        text: e['text'] as String,
        sentAt: DateTime.fromMillisecondsSinceEpoch((e['sent_at'] as int) * 1000),
        vanishAfter: e['vanish_secs'] == null ? null : Duration(seconds: e['vanish_secs'] as int),
        group: e['group'] as String?,
        replyTo: e['reply_to'] as String?,
        file: file is Map ? MeshFileInfo(file['id'] as String, file['name'] as String, file['mime'] as String, file['size'] as int) : null,
        warnings: warnings(),
        via: via,
        isMine: e['mine'] == true,
      ),
      'reaction' || 'edit' || 'delete' || 'read' => MeshChange(
        id,
        contact: contact,
        group: e['group'] as String?,
        kind: MeshChangeKind.values.byName(e['type'] as String),
        messageId: e['to'] as String,
        text: (e['emoji'] ?? e['text']) as String? ?? '',
        isMine: e['mine'] == true,
      ),
      'file' when e['stored'] != null => MeshFileReady(id, file as String, e['stored'] as int, warnings()),
      'profile' => MeshProfilePart(
        id,
        contact: contact,
        revision: e['revision'] as int,
        part: e['part'] as int,
        of: e['of'] as int,
        bio: e['bio'] as String,
        picture: base64Decode(e['picture'] as String),
        warnings: warnings(),
      ),
      'linked' => MeshLinked(id),
      'unlinked' => MeshUnlinked(id),
      'people' => MeshPeopleChanged(id),
      'shared' => MeshShared(id, e['data'] as String),
      'history' => MeshHistory(id, e['file'] as String),
      'group' => MeshGroupChanged(id, e['group'] as String),
      'locked_message' => MeshLockedMessage(id),
      'sent' => MeshSent(id, contact, message),
      'delivered' => MeshDelivered(id, contact, message, via),
      'expired' => MeshExpired(id, contact, message),
      'unreadable' => MeshUnreadable(id, contact),
      'restored' => MeshRestored(id, contact),
      'lost_contact' => MeshLostContact(id, e['name'] as String),
      'nearby' => MeshNearby(id, contact, e['name'] as String),
      'help' => MeshHelpChanged(id),
      'radio' => MeshRadioChanged(id, e['what'] as String),
      _ => null,
    };
  }
}

/// A piece of what a contact shows about themselves. The bio is in each piece,
/// and the picture is whole once all [of] pieces of a [revision] are there.
class MeshProfilePart extends MeshEvent {
  const MeshProfilePart(
    super.id, {
    required this.contact,
    required this.revision,
    required this.part,
    required this.of,
    required this.bio,
    required this.picture,
    required this.warnings,
  });

  final int contact, revision, part, of;
  final String bio;
  final Uint8List picture;
  final List<String> warnings;

  /// The most that [MeshBle.sendProfilePart] takes of a picture, and how many times.
  static const maxBytes = 2200, maxParts = 5, maxBioBytes = 480;
}

class MeshMessage extends MeshEvent {
  const MeshMessage(
    super.id, {
    required this.contact,
    required this.name,
    required this.messageId,
    required this.text,
    required this.sentAt,
    required this.vanishAfter,
    required this.group,
    required this.replyTo,
    required this.file,
    required this.warnings,
    this.via,
    this.isMine = false,
  });

  /// Written by this person on another device, to [contact] or [group].
  final bool isMine;
  final int contact;
  final String name;
  final String messageId;

  /// For a file, its caption.
  final String text;
  final DateTime sentAt;
  final Duration? vanishAfter;

  /// Null for a private message.
  final String? group;
  final String? replyTo;
  final MeshFileInfo? file;

  /// What the on-phone scan found. Empty does not mean safe.
  final List<String> warnings;
  final MeshVia? via;
}

/// The last step into this phone. Whether other phones passed it on before
/// that is hidden on purpose.
enum MeshVia { bluetooth, internet }

enum MeshChangeKind { reaction, edit, delete, read }

/// Something about an earlier message. Before an edit or a delete, check that
/// [contact] wrote the original: the engine keeps no history and cannot.
class MeshChange extends MeshEvent {
  const MeshChange(
    super.id, {
    required this.contact,
    required this.group,
    required this.kind,
    required this.messageId,
    required this.text,
    this.isMine = false,
  });

  /// Done by this person on another device.
  final bool isMine;
  final int contact;
  final String? group;
  final MeshChangeKind kind;
  final String messageId;

  /// The emoji, empty if taken back, or the new text.
  final String text;
}

/// A file's contents arrived. Read them with [MeshBle.openFile].
class MeshFileReady extends MeshEvent {
  const MeshFileReady(super.id, this.fileId, this.stored, this.warnings);
  final String fileId;
  final int stored;
  final List<String> warnings;
}

/// This device belongs to the other phone's account now.
class MeshLinked extends MeshEvent {
  const MeshLinked(super.id);
}

/// The main phone took this device off. Everything on it is already erased.
class MeshUnlinked extends MeshEvent {
  const MeshUnlinked(super.id);
}

/// Something about usernames. [what] is one of: reserved, released, lost,
/// wrong (the server hands out other keys for this person's name), found,
/// sent, asked (a request came), accepted; or why it did not work: offline,
/// taken, nobody, busy, refused.
class MeshNameEvent extends MeshEvent {
  const MeshNameEvent(super.id, this.what, this.name, {this.isChanged = false});
  final String what, name;

  /// With `found`: other keys than the last time this phone used the name.
  final bool isChanged;
}

/// Someone who found this person's username and asks to chat.
class MeshNameRequest {
  const MeshNameRequest(this.id, this.name, this.text);
  final String id, name, text;
}

class MeshNames {
  const MeshNames({this.isOn = false, this.mine, this.isWrong = false, this.asked = const [], this.waiting = const []});
  final bool isOn;
  final String? mine;

  /// The server hands out other keys for [mine].
  final bool isWrong;
  final List<MeshNameRequest> asked;

  /// Usernames that were asked and have not answered.
  final List<String> waiting;
}

/// Read [MeshBle.contacts] again.
class MeshPeopleChanged extends MeshEvent {
  const MeshPeopleChanged(super.id);
}

/// What the app gave to [MeshBle.share] on another device.
class MeshShared extends MeshEvent {
  const MeshShared(super.id, this.data);
  final String data;
}

/// The chats from the main phone are coming, as a file with this id.
class MeshHistory extends MeshEvent {
  const MeshHistory(super.id, this.fileId);
  final String fileId;
}

/// A group was made, changed or left. Read [MeshBle.groups] again.
class MeshGroupChanged extends MeshEvent {
  const MeshGroupChanged(super.id, this.group);
  final String group;
}

/// Someone in range called for help, is fine again or is coming. See [MeshBle.helps].
class MeshHelpChanged extends MeshEvent {
  const MeshHelpChanged(super.id);
}

/// A call for help. Anyone can send one, under any name.
class MeshHelp {
  const MeshHelp(
    this.id, {
    required this.at,
    required this.reason,
    required this.name,
    required this.place,
    required this.isMine,
    required this.coming,
  });
  final String id;
  final DateTime at;

  /// The app gives these a meaning.
  final int reason;
  final String name;
  final String place;
  final bool isMine;

  /// The names of those on their way.
  final List<String> coming;
}

/// Something arrived while locked. It comes in full after [MeshBle.unlock].
class MeshLockedMessage extends MeshEvent {
  const MeshLockedMessage(super.id);
}

/// The relay has this message, and the other phone may not yet.
class MeshSent extends MeshEvent {
  const MeshSent(super.id, this.contact, this.messageId);
  final int contact;
  final String messageId;
}

class MeshDelivered extends MeshEvent {
  const MeshDelivered(super.id, this.contact, this.messageId, [this.via]);
  final int contact;
  final String messageId;

  /// How the receipt came back.
  final MeshVia? via;
}

/// Not delivered within 72 hours.
class MeshExpired extends MeshEvent {
  const MeshExpired(super.id, this.contact, this.messageId);
  final int contact;
  final String messageId;
}

class MeshUnreadable extends MeshEvent {
  const MeshUnreadable(super.id, this.contact);
  final int contact;
}

/// This contact moved their account to another phone with a recovery key. If
/// they did not, someone else did, so the app should say it clearly.
class MeshRestored extends MeshEvent {
  const MeshRestored(super.id, this.contact);
  final int contact;
}

/// After a recovery: someone who has to be added again.
class MeshLostContact extends MeshEvent {
  const MeshLostContact(super.id, this.name);
  final String name;
}

/// A contact's phone is connected directly.
class MeshNearby extends MeshEvent {
  const MeshNearby(super.id, this.contact, this.name);
  final int contact;
  final String name;
}

/// For a status line and for testing, such as `on`, `off` or `dialing`.
class MeshRadioChanged extends MeshEvent {
  const MeshRadioChanged(super.id, this.what);
  final String what;
}

typedef MeshLink = ({String url, String front, String owner, List<String> warnings});

class MeshBle {
  MeshBle._();
  static final instance = MeshBle._();

  static const _methods = MethodChannel('mesh_ble');
  static const _events = EventChannel('mesh_ble/events');

  final _unlocked = StreamController<void>.broadcast();

  /// Asks for Bluetooth and notifications. False if Bluetooth was refused.
  Future<bool> askPermissions() async => await _invoke<bool>('askPermissions') ?? false;

  /// Whether this phone already has an identity.
  Future<bool> isSetUp() async => await _invoke<bool>('isSetUp') ?? false;

  /// Starts the engine and the radio. [name] is what contacts will see; it is
  /// used only the first time.
  Future<void> start(String name) => _invoke<void>('start', name);

  Future<void> stop() => _invoke<void>('stop');

  /// Everything that happened, oldest first, starting with what arrived while
  /// the screens were closed or the app was locked. Listen once, and [acknowledge] what you stored.
  Stream<MeshEvent> events() {
    final out = StreamController<MeshEvent>();
    StreamSubscription<dynamic>? live;
    StreamSubscription<void>? unlocks;
    // Live events wait here until the backlog is out.
    List<String>? waiting;
    var seen = 0;

    void emit(Map<String, dynamic> e) {
      final id = e['id'] as int;
      if (id > 0 && id <= seen) return;
      if (id > 0) seen = id;
      final parsed = MeshEvent._parse(e);
      if (parsed != null && !out.isClosed) out.add(parsed);
    }

    void emitText(String e) => emit(jsonDecode(e) as Map<String, dynamic>);

    Future<void> backlog() async {
      if (waiting != null) return;
      waiting = [];
      try {
        for (final e in await _command({'cmd': 'pending'}) as List) {
          emit(e as Map<String, dynamic>);
        }
      } on MeshException catch (e) {
        // While locked there is nothing to show yet.
        if (e.code != 'Locked' && !out.isClosed) out.addError(e);
      }
      final held = waiting!;
      waiting = null;
      held.forEach(emitText);
    }

    out.onListen = () {
      // Listen before asking for the backlog, so nothing falls in between.
      live = _events.receiveBroadcastStream().listen((e) {
        final w = waiting;
        w == null ? emitText(e as String) : w.add(e as String);
      });
      unlocks = _unlocked.stream.listen((_) => backlog());
      backlog();
    };
    out.onCancel = () async {
      // Both at once: a late cancel would silence whoever listens next.
      await Future.wait([?live?.cancel(), ?unlocks?.cancel()]);
    };
    return out.stream;
  }

  /// Lets the engine forget this event and all before it.
  Future<void> acknowledge(MeshEvent e) async {
    if (e.id > 0) await _command({'cmd': 'ack', 'up_to': e.id});
  }

  // Adding someone takes three steps: one phone shows [invite], the other
  // passes it to [accept] and shows the answer, and the first [finish]es.

  Future<String> invite() async => (await _command({'cmd': 'invite'}))['card'] as String;

  Future<({int contact, String card})> accept(String card) async {
    final r = await _command({'cmd': 'accept', 'card': card});
    return (contact: r['contact'] as int, card: r['card'] as String);
  }

  Future<int> finish(String card) async => (await _command({'cmd': 'finish', 'card': card}))['contact'] as int;

  // Usernames, through a server of their own. What comes of these arrives as a
  // [MeshNameEvent].

  /// Null turns usernames off, and nothing is sent then.
  Future<void> setNameServer(String? url) => _command({'cmd': 'name_server', 'url': url ?? ''});

  Future<MeshNames> names() async {
    final n = await _command({'cmd': 'names'}) as Map<String, dynamic>;
    return MeshNames(
      isOn: n['on'] as bool,
      mine: n['mine'] as String?,
      isWrong: n['wrong'] as bool,
      asked: [for (final a in n['asked'] as List) MeshNameRequest(a['id'] as String, a['name'] as String, a['text'] as String)],
      waiting: [for (final a in n['asks'] as List) a['name'] as String],
    );
  }

  Future<void> reserveName(String name) => _command({'cmd': 'name_reserve', 'name': name});
  Future<void> releaseName() => _command({'cmd': 'name_release'});
  Future<void> findName(String name) => _command({'cmd': 'name_find', 'name': name});

  /// Asks the one that was last found.
  Future<void> askByName(String text) => _command({'cmd': 'name_ask', 'text': text});
  Future<int> acceptName(String id) async => (await _command({'cmd': 'name_accept', 'id': id}))['contact'] as int;
  Future<void> declineName(String id) => _command({'cmd': 'name_decline', 'id': id});

  // Several devices of one person. The new one shows [invite], the main phone
  // passes it to [linkDevice] and shows the answer, and the new one takes that
  // with [finishLink]. [MeshLinked] follows once the two have been in touch.

  Future<String> linkDevice(String card) async => (await _command({'cmd': 'link_device', 'card': card}))['card'] as String;

  Future<void> finishLink(String card) => _command({'cmd': 'finish_link', 'card': card});

  Future<List<MeshDevice>> devices() async => [
    for (final d in await _command({'cmd': 'devices'}) as List)
      MeshDevice(d['id'] as int, d['name'] as String, isReady: d['ready'] as bool, isMain: d['main'] as bool),
  ];

  /// It erases itself when it hears of this, and gets nothing more.
  Future<void> unlink(int device) => _command({'cmd': 'unlink', 'device': device});

  /// Sends the app's own [data] to this person's other devices, as [MeshShared].
  Future<void> share(String data) => _command({'cmd': 'share', 'data': data});

  /// Sends the app's chats to a new device, through the relay.
  Future<void> sendHistory(int device, String chats) => _command({'cmd': 'send_history', 'device': device, 'chats': chats});

  Future<List<MeshContact>> contacts() async => [
    for (final c in await _command({'cmd': 'contacts'}) as List)
      MeshContact(
        c['id'] as int,
        c['name'] as String,
        c['safety'] as String?,
        isQuantumSafe: c['quantum'] as bool,
        isRecoverable: c['recoverable'] as bool,
      ),
  ];

  /// Returns the message's id. It is kept for 72 hours until it gets through.
  Future<String> send(int contact, String text, {String? replyTo, Duration? vanishAfter}) =>
      _send({'cmd': 'send', 'contact': contact, 'text': text, 'to': ?replyTo, 'vanish_secs': ?vanishAfter?.inSeconds});

  Future<String> _send(Map<String, dynamic> c) async => (await _command(c))['msg'] as String;

  // About an earlier message. Give either [contact] or [group].

  /// An empty [emoji] takes the reaction back.
  Future<void> react(String messageId, String emoji, {int? contact, String? group}) =>
      _send({'cmd': 'react', 'contact': ?contact, 'group': ?group, 'to': messageId, 'emoji': emoji});

  Future<void> edit(String messageId, String text, {int? contact, String? group}) =>
      _send({'cmd': 'edit', 'contact': ?contact, 'group': ?group, 'to': messageId, 'text': text});

  /// Asks the other phones to delete it. They may have seen or copied it.
  Future<void> delete(String messageId, {int? contact, String? group}) =>
      _send({'cmd': 'delete', 'contact': ?contact, 'group': ?group, 'to': messageId});

  /// Sends one contact a piece of this person's profile. A [MeshDelivered] with
  /// the returned id follows, or a [MeshExpired] after three days.
  Future<String> sendProfilePart(
    int contact, {
    required int revision,
    required int part,
    required int of,
    required String bio,
    required Uint8List picture,
  }) => _send({
    'cmd': 'send_profile',
    'contact': contact,
    'revision': revision,
    'part': part,
    'of': of,
    'bio': bio,
    'picture': base64Encode(picture),
  });

  /// Tells [contact] that everything up to this message was read.
  Future<void> markRead(int contact, String messageId) => _send({'cmd': 'read', 'contact': contact, 'to': messageId});

  Future<void> remove(int contact) => _command({'cmd': 'remove', 'contact': contact});

  // Groups. Only the person who made one can change who is in it.

  Future<List<MeshGroup>> groups() async => [
    for (final g in await _command({'cmd': 'groups'}) as List)
      MeshGroup(
        g['id'] as String,
        g['name'] as String,
        isAdmin: g['admin'] as bool,
        members: (g['members'] as List).cast<int>(),
        strangers: g['strangers'] as int,
      ),
  ];

  Future<String> createGroup(String name, List<int> members) async =>
      (await _command({'cmd': 'create_group', 'name': name, 'members': members}))['group'] as String;

  /// Replaces the list, which also removes people.
  Future<void> setMembers(String group, List<int> members) => _command({'cmd': 'set_members', 'group': group, 'members': members});

  Future<void> leaveGroup(String group) => _command({'cmd': 'leave_group', 'group': group});

  Future<String> sendToGroup(String group, String text, {String? replyTo, Duration? vanishAfter}) =>
      _send({'cmd': 'send', 'group': group, 'text': text, 'to': ?replyTo, 'vanish_secs': ?vanishAfter?.inSeconds});

  // The internet, which is off until there is a relay. Files need it.

  /// Android only, and needs the Orbot app. While Orbot is off, nothing goes
  /// over the internet.
  Future<void> setTor(bool on) => _command({'cmd': 'set_tor', 'on': on});

  /// Turns a voice note into text on this phone. [model] and [vad] are the
  /// paths of a language file of tinyasr and its speech finder.
  Future<String> writeOut(Uint8List note, {required String model, required String vad, required String language}) async {
    final j = jsonDecode(
      (await _invoke<String>('writeOut', [
        jsonEncode({'model': model, 'vad': vad, 'lang': language}),
        note,
      ]))!,
    ) as Map<String, dynamic>;
    return j['ok'] as String? ?? (throw MeshException(j['error'] as String));
  }

  /// An `https://` address, or null to use only Bluetooth.
  Future<void> setRelay(String? url) => _command({'cmd': 'set_relay', 'url': url ?? ''});

  /// Give either [contact] or [group]. `stored` opens the sender's own copy.
  Future<({String messageId, int stored})> sendFile(
    Uint8List data, {
    int? contact,
    String? group,
    required String name,
    required String mime,
    String caption = '',
    Duration? vanishAfter,
  }) async {
    assert((contact == null) != (group == null));
    final c = {
      'cmd': 'send_file',
      'contact': ?contact,
      'group': ?group,
      'name': name,
      'mime': mime,
      'caption': caption,
      'vanish_secs': ?vanishAfter?.inSeconds,
    };
    final r = _result(await _invoke<String>('sendFile', [jsonEncode(c), data]));
    return (messageId: r['msg'] as String, stored: r['stored'] as int);
  }

  // Moving to another phone. The new one shows [moveIn], the old one passes it
  // to [moveOut] and shows the answer, and the new one takes that with
  // [moveScan]. [MeshStatus.move] tells the rest. At `ready` the old phone
  // calls [moveBegin], [moveFile] for each file, and [moveFinish]. In the end
  // it erases itself, and the new one is the account, unlocked.

  Future<String> moveIn() async => (await _command({'cmd': 'move_in'}))['card'] as String;
  Future<void> moveScan(String card) => _command({'cmd': 'move_scan', 'card': card});
  Future<String> moveOut(String pin, String card) async =>
      (await _command({'cmd': 'move_out', 'pin': pin, 'card': card}))['card'] as String;

  /// Returns files that came but were not shown yet. They have to go along.
  Future<List<int>> moveBegin(int bytes) async =>
      ((await _command({'cmd': 'move_begin', 'bytes': bytes}))['also'] as List).cast<int>();
  Future<void> moveFile(int stored, Uint8List data) async => _result(
    await _invoke<String>('sendFile', [
      jsonEncode({'cmd': 'move_file', 'number': stored}),
      data,
    ]),
  );
  Future<void> moveFinish() => _command({'cmd': 'move_finish'});

  /// Throws `TooLate` after the point of no return.
  Future<void> moveCancel() => _command({'cmd': 'move_cancel'});

  /// Keeps the screen on.
  Future<void> stayAwake(bool on) => _invoke<void>('stayAwake', on);

  /// Null if the file was deleted or the app is locked.
  Future<Uint8List?> openFile(int stored) => _invoke<Uint8List>('openFile', stored);

  /// The full address of a link in a message, with its host in two parts: what
  /// anyone can put in front, and the name that someone really registered.
  Future<MeshLink> readLink(String link) async {
    final r = await _command({'cmd': 'link', 'text': link});
    return (
      url: r['url'] as String,
      front: r['front'] as String,
      owner: r['owner'] as String,
      warnings: [for (final w in r['warnings'] as List) '${w['level']}: ${w['reason']} (${w['about']})'],
    );
  }

  Future<void> deleteFile(int stored) => _invoke<void>('deleteFile', stored);

  // Calls for help. They are not private, and they work while locked.

  Future<List<MeshHelp>> helps() => _helps({'cmd': 'helps'});

  /// Ends an earlier call of this phone. Lasts 30 minutes.
  Future<List<MeshHelp>> callForHelp(int reason, {String name = '', String place = ''}) =>
      _helps({'cmd': 'help_call', 'reason': reason, 'name': name, 'place': place});
  Future<List<MeshHelp>> endHelp() => _helps({'cmd': 'help_over'});

  /// Tells the caller that someone is on their way.
  Future<List<MeshHelp>> comeToHelp(String call, {String name = ''}) => _helps({'cmd': 'help_come', 'call': call, 'name': name});

  Future<List<MeshHelp>> _helps(Map<String, Object?> c) async => [
    for (final h in (await _command(c))['calls'] as List)
      MeshHelp(
        h['id'] as String,
        at: DateTime.fromMillisecondsSinceEpoch((h['at'] as int) * 1000),
        reason: h['reason'] as int,
        name: h['name'] as String,
        place: h['place'] as String,
        isMine: h['mine'] as bool,
        coming: (h['coming'] as List).cast<String>(),
      ),
  ];

  // The PIN. Messages still arrive while locked, but stay sealed.

  Future<void> setPin(String pin) => _command({'cmd': 'set_pin', 'pin': pin});

  /// A second PIN that opens an empty app.
  Future<void> setDecoyPin(String pin) => _command({'cmd': 'set_decoy', 'pin': pin});

  Future<void> lock() => _command({'cmd': 'lock'});

  /// Throws `WrongPin`, or `Wait` after too many wrong ones.
  Future<void> unlock(String pin) async {
    await _command({'cmd': 'unlock', 'pin': pin});
    _unlocked.add(null);
  }

  /// Whether this is the PIN in use. Throws `WrongPin` or `Wait`, as [unlock] does.
  Future<void> checkPin(String pin) => _command({'cmd': 'check_pin', 'pin': pin});

  /// Whether Apple may wake this phone when a message comes over the internet.
  /// Null on Android, where the app keeps running by itself.
  Future<bool?> wakes() => _invoke<bool>('wakes');

  Future<void> setWakes(bool on) => _invoke<void>('setWakes', on);

  /// Null if the phone has no strong face or fingerprint check set up.
  Future<MeshBiometrics?> biometrics() async {
    final r = await _invoke<List<Object?>>('biometrics');
    if (r == null) return null;
    final name = r[0]! as String;
    return MeshBiometrics(name.isEmpty ? 'Face or fingerprint' : name, isOn: r[1]! as bool);
  }

  /// Asks for a face or finger, and from then on gives it this PIN. Call
  /// [checkPin] first. Throws `Cancelled`, `TooMany` or `Failed`.
  Future<void> saveBiometric(String pin, {required String title, required String cancel}) =>
      _invoke<void>('saveBiometric', [title, cancel, pin]);

  /// The PIN, for [unlock]. Throws as [saveBiometric], or `Changed` if a face
  /// or finger was added to the phone, which turns this off.
  Future<String> biometricPin({required String title, required String cancel}) async =>
      (await _invoke<String>('biometricPin', [title, cancel]))!;

  Future<void> clearBiometric() => _invoke<void>('clearBiometric');

  // The recovery key: 24 words that bring the account, the contacts and the
  // groups to a new phone. Not the messages.

  /// Makes a new one. It counts only after [keepRecovery], and until then an
  /// older one still works.
  Future<String> newRecovery() async => (await _command({'cmd': 'new_recovery'}))['words'] as String;

  /// Starts using the words from [newRecovery], and writes the backup file.
  Future<void> keepRecovery(String words) => _command({'cmd': 'keep_recovery', 'words': words});

  /// Whether the backup file is on this phone.
  Future<bool> hasBackup() async => await _invoke<bool>('hasBackup') ?? false;

  /// Lets the person put a copy of the file somewhere. False if they did not.
  Future<bool> exportBackup() async => await _invoke<bool>('exportBackup') ?? false;

  /// Lets the person choose a backup file. Null if they did not.
  Future<Uint8List?> pickBackup() => _invoke<Uint8List>('pickBackup');

  /// On a phone with no account: takes one over. Give no [file] to use the one
  /// on this phone. Call [start] next, and make a new recovery key: contacts
  /// accept each only once. Throws `WrongWords` or `NoBackup`.
  Future<void> recover(String words, [Uint8List? file]) => _invoke<void>('recover', [words, file]);

  /// The app's own chat history, kept behind the PIN. At most about 4 MB.
  Future<String> loadChats() async => (await _command({'cmd': 'load_chats'}))['chats'] as String;

  Future<void> saveChats(String chats) => _command({'cmd': 'save_chats', 'chats': chats});

  /// Deletes everything at once, also while locked. There is no way back.
  Future<void> wipe() => _command({'cmd': 'wipe'});

  Future<MeshStatus> status() async {
    final r = await _command({'cmd': 'status'});
    return MeshStatus(
      links: r['links'] as int,
      carrying: r['carrying'] as int,
      isLocked: r['locked'] as bool,
      hasPin: r['has_pin'] as bool,
      hasRecovery: r['has_recovery'] as bool,
      wait: Duration(seconds: r['wait_secs'] as int),
      name: r['name'] as String? ?? '',
      isLinked: r['linked'] == true,
      isTorOn: r['tor'] == true,
      isWoken: r['woken'] == true,
      move: switch (r['moving']) {
        final Map<String, dynamic> m => MeshMove(
          MeshMoveStep.values.byName(m['step'] as String),
          isOld: m['role'] == 'old',
          done: m['done'] as int,
          total: m['total'] as int,
          waiting: m['waiting'] as int,
          isStuck: m['stuck'] as bool,
        ),
        _ => null,
      },
      relay: r['relay'] as String?,
      isOnline: r['online'] as bool,
      nearby: (r['nearby'] as List).cast<int>(),
    );
  }

  /// Times of radio events, without any message text.
  Future<String> log() async => await _invoke<String>('log') ?? '';

  Future<T?> _invoke<T>(String method, [Object? argument]) async {
    try {
      return await _methods.invokeMethod<T>(method, argument);
    } on PlatformException catch (e) {
      throw MeshException(e.code);
    }
  }

  Future<dynamic> _command(Map<String, dynamic> c) async => _result(await _invoke<String>('command', jsonEncode(c)));

  dynamic _result(String? reply) {
    final r = jsonDecode(reply!) as Map<String, dynamic>;
    final error = r['error'] as String?;
    if (error != null) throw MeshException(error);
    return r['ok'];
  }
}
