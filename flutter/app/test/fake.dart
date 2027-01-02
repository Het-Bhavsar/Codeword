import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/look.dart' show homeRelay;
import 'package:meshchat/phone.dart';

const _list = [
  'ocean', 'tiger', 'velvet', 'ladder', 'cousin', 'museum', 'pepper', 'glory', 'sunset', 'anchor', 'winter', 'random', //
  'fabric', 'output', 'jungle', 'noble', 'quick', 'silver', 'harbor', 'echo', 'merit', 'canyon', 'yellow', 'bridge',
];

/// Stands in for the phone side: answers commands and sends events.
class FakePhone extends Phone {
  // The phone's own parts.
  Picked? toPick;
  List<Uint8List> photos = [];
  bool hasMic = true;
  void Function(String)? camera;
  final opened = <Uri>[];

  /// Where a server answers.
  final servers = <String>{};
  final shared = <(String, int)>[];
  String? sharedText;
  final mic = FakeMic();
  final sounds = <FakeSound>[];

  @override
  Future<Picked?> pickFile() async => toPick;
  @override
  Future<List<Uint8List>> pickPhotos() async => photos;
  @override
  Future<Uint8List?> takePhoto() async => photos.firstOrNull;
  @override
  Future<bool> isServer(String url) async => servers.contains(url);
  @override
  Future<bool> openLink(Uri link) async {
    opened.add(link);
    return true;
  }

  @override
  Future<void> shareText(String text, Rect from) async => sharedText = text;
  @override
  Future<void> shareFile(Uint8List data, String name, String mime, Rect from) async => shared.add((name, data.length));
  @override
  Future<Recording?> record() async => hasMic ? mic : null;
  @override
  Sound play(Uint8List data, String mime) {
    sounds.add(FakeSound());
    return sounds.last;
  }

  @override
  Widget scanner(void Function(String code) onCode, VoidCallback onRefused) {
    camera = onCode;
    return const ColoredBox(color: Color(0xFF334455));
  }

  @override
  Future<void> tidy() async {}

  // Language files: what is there, and what was fetched.
  final words = <String>{}, fetched = <String>[];
  bool hasWeb = true;
  Completer<String>? said;
  final wrote = <Map<String, dynamic>>[];
  @override
  Future<String> wordsPath(String file) async => '/voice/$file';
  @override
  Future<bool> hasWords(String file) async => words.contains(file);
  @override
  Future<void> getWords(String file, void Function(int bytes) onBytes) async {
    if (!hasWeb) throw Exception('no internet');
    onBytes(1000);
    fetched.add(file);
    words.add(file);
  }

  @override
  Future<void> dropWords() async => words.clear();

  FakePhone(WidgetTester tester) {
    final m = tester.binding.defaultBinaryMessenger;
    Phone.on = this;
    m.setMockMethodCallHandler(const MethodChannel('mesh_ble'), _call);
    m.setMockStreamHandler(
      const EventChannel('mesh_ble/events'),
      MockStreamHandler.inline(
        onListen: (_, s) {
          _sink = s;
        },
        onCancel: (_) {
          _sink = null;
        },
      ),
    );
    m.setMockMethodCallHandler(SystemChannels.platform, (c) async {
      if (c.method == 'Clipboard.setData') clipboard = (c.arguments as Map)['text'] as String;
      if (c.method == 'Clipboard.getData') return {'text': clipboard};
      return null;
    });
  }

  MockStreamHandlerEventSink? _sink;
  String clipboard = '';
  bool isSetUp = true, locked = false, hasPin = false, online = true;
  String? relay = homeRelay;
  String pin = '', chats = '', name = 'Asha';
  List<Map<String, Object?>> contacts = [], groups = [];
  List<int> nearby = [];
  bool linked = false;
  List<Map<String, Object?>> devices = [];
  List<Object?>? biometrics;
  bool? wakes;
  String? facePin, recovery, backup;
  int wait = 0;
  List<Map<String, Object?>> helps = [];
  bool tor = false;

  /// How far a move to another phone is, as the engine says it.
  Map<String, Object?>? moving;
  void move(String role, String step, {int done = 0, int total = 0, bool stuck = false}) =>
      moving = {'role': role, 'step': step, 'done': done, 'total': total, 'waiting': 0, 'stuck': stuck};
  bool awake = false;

  /// The engine is gone.
  bool broken = false;
  String? nameServer, myName;
  bool nameWrong = false;
  List<Map<String, Object?>> asked = [], asks = [];

  void nameNews(String what, [String name = '', bool changed = false]) =>
      _sink?.success(jsonEncode({'id': 0, 'type': 'name', 'what': what, 'name': name, 'changed': changed}));
  bool refusesFace = false, exported = false;
  final commands = <Map<String, dynamic>>[];
  final kept = <Map<String, Object?>>[];
  final files = <int, Uint8List>{};
  int _next = 1, _event = 1;

  Iterable<Map<String, dynamic>> sent(String cmd) => commands.where((c) => c['cmd'] == cmd);

  void event(Map<String, Object?> e) {
    final full = {'id': _event++, 'warnings': <Object>[], ...e};
    kept.add(full);
    if (!locked) _sink?.success(jsonEncode(full));
  }

  Future<Object?> _call(MethodCall call) async {
    switch (call.method) {
      case 'isSetUp':
        return isSetUp;
      case 'askPermissions':
        return true;
      case 'start':
        isSetUp = true;
      case 'stayAwake':
        awake = call.arguments as bool;
      case 'wakes':
        return wakes;
      case 'setWakes':
        wakes = call.arguments as bool;
      case 'biometrics':
        return biometrics == null ? null : [biometrics![0], facePin != null];
      case 'saveBiometric':
        if (refusesFace) throw PlatformException(code: 'Cancelled');
        facePin = (call.arguments as List)[2] as String;
      case 'biometricPin':
        if (refusesFace) throw PlatformException(code: 'Cancelled');
        return facePin;
      case 'clearBiometric':
        facePin = null;
      case 'hasBackup':
        return backup != null;
      case 'exportBackup':
        return exported = true;
      case 'pickBackup':
        return Uint8List.fromList([1]);
      case 'recover':
        if ((call.arguments as List)[0] != 'the right words') throw PlatformException(code: 'WrongWords');
        contacts = [
          {'id': 1, 'name': 'Ben Roy', 'safety': '11111 22222'},
        ];
      case 'writeOut':
        wrote.add(jsonDecode((call.arguments as List)[0] as String) as Map<String, dynamic>);
        final r = await said!.future;
        return r == 'BAD' ? jsonEncode({'error': 'Audio'}) : jsonEncode({'ok': r});
      case 'openFile':
        return files[call.arguments as int];
      case 'deleteFile':
        files.remove(call.arguments as int);
      case 'sendFile':
        final [String json, Uint8List data] = call.arguments as List;
        commands.add(jsonDecode(json) as Map<String, dynamic>);
        files[_next] = data;
        return jsonEncode({
          'ok': {'msg': 'm$_next', 'stored': _next++},
        });
      case 'command' when broken:
        throw PlatformException(code: 'NotStarted');
      case 'command':
        final c = jsonDecode(call.arguments as String) as Map<String, dynamic>;
        commands.add(c);
        final r = _run(c);
        return jsonEncode(r is String ? {'error': r} : {'ok': r});
    }
    return null;
  }

  Map<String, Object?> help({String name = '', String place = '', int reason = 0, bool mine = false}) => {
    'id': 'h${_next++}', 'at': DateTime.now().millisecondsSinceEpoch ~/ 1000, 'reason': reason, 'name': name, 'place': place, //
    'mine': mine, 'coming': <String>[],
  };

  Object _run(Map<String, dynamic> c) {
    final cmd = c['cmd'] as String;
    if (locked && !const ['status', 'unlock', 'wipe', 'helps', 'help_call', 'help_over', 'help_come'].contains(cmd)) return 'Locked';
    switch (cmd) {
      case 'pending':
        return kept;
      case 'ack':
        kept.removeWhere((e) => (e['id']! as int) <= (c['up_to'] as int));
      case 'contacts':
        return [
          for (final c in contacts) {'quantum': false, 'recoverable': false, ...c},
        ];
      case 'groups':
        return groups;
      case 'status':
        return {
          'name': name, 'links': nearby.length, 'carrying': 0, 'locked': locked, 'has_pin': hasPin, //
          'has_recovery': recovery != null,
          'wait_secs': wait,
          'relay': relay,
          'online': online,
          'nearby': nearby,
          'linked': linked,
          'tor': tor,
          'woken': wakes ?? false,
          'moving': moving,
        };
      case 'helps' || 'help_come':
        return {'calls': helps};
      case 'help_call':
        helps.add(help(name: c['name'] as String, place: c['place'] as String, reason: c['reason'] as int, mine: true));
        return {'calls': helps};
      case 'help_over':
        helps.removeWhere((h) => h['mine'] == true);
        return {'calls': helps};
      case 'load_chats':
        return {'chats': chats};
      case 'set_relay':
        relay = c['url'] == '' ? null : c['url'] as String;
      case 'set_tor':
        tor = c['on'] as bool;
      case 'save_chats':
        chats = c['chats'] as String;
      case 'set_pin':
        pin = c['pin'] as String;
        hasPin = true;
      case 'check_pin':
        if (c['pin'] != pin) return 'WrongPin';
      case 'new_recovery':
        return {
          'words': [for (var i = 0; i < 24; i++) _list[i]].join(' '),
        };
      case 'keep_recovery':
        recovery = c['words'] as String;
      case 'lock':
        locked = true;
      case 'unlock':
        if (c['pin'] != pin) return 'WrongPin';
        locked = false;
      case 'name_server':
        nameServer = c['url'] == '' ? null : c['url'] as String;
      case 'names':
        return {'on': nameServer != null, 'mine': myName, 'wrong': nameWrong, 'asks': asks, 'asked': asked};
      case 'name_reserve' || 'name_find':
        if (!(c['name'] as String).contains('.')) return 'BadName';
      case 'name_ask':
        if ((c['text'] as String).contains('.com')) return 'HasLink';
        asks.add({'name': 'noor.5127', 'at': 0, 'sent': true});
      case 'name_accept':
        final a = asked.firstWhere((a) => a['id'] == c['id']);
        asked.remove(a);
        contacts.add({'id': 9, 'name': a['name'], 'safety': '12345 ' * 12});
        return {'contact': 9};
      case 'name_decline':
        asked.removeWhere((a) => a['id'] == c['id']);
      case 'move_in':
        move('new', 'shows');
        return {'card': 'move1:${'N' * 43}', 'moving': moving};
      case 'move_scan':
        if (!(c['card'] as String).startsWith('move2:')) return 'BadCard';
        move('new', 'moving');
      case 'move_out':
        if (relay == null) return 'NoRelay';
        if (c['pin'] != pin) return 'WrongPin';
        if (!(c['card'] as String).startsWith('move1:')) return 'BadCard';
        move('old', 'shows');
        return {'card': 'move2:${'O' * 130}', 'moving': moving};
      case 'move_begin':
        move('old', 'moving', total: c['bytes'] as int);
        return {
          'also': [77],
        };
      case 'move_file':
        break;
      case 'move_cancel':
        if (const ['last', 'sent'].contains(moving?['step'])) return 'TooLate';
        moving = null;
      case 'invite':
        return {'card': 'mesh1:${'MYCODE' * 38}'};
      case 'devices':
        return devices;
      case 'link_device':
        if (c['card'] != 'NEWDEVICE' * 30) return 'BadCard';
        devices.add({'id': 77, 'name': 'Tablet', 'ready': false, 'main': false});
        return {'device': 77, 'card': 'ANSWER' * 42};
      case 'finish_link':
        if (c['card'] != 'ANSWER' * 42) return 'BadCard';
        devices.add({'id': 70, 'name': 'Main phone', 'ready': true, 'main': true});
      case 'unlink':
        devices.removeWhere((d) => d['id'] == c['device']);
      case 'finish':
        if (c['card'] != 'ANSWER') return 'BadCard';
        contacts.add({'id': 9, 'name': 'Zoya', 'safety': '12345 ' * 12});
        return {'contact': 9};
      case 'accept':
        if (c['card'] != 'INVITE') return 'BadCard';
        contacts.add({'id': 9, 'name': 'Zoya', 'safety': '12345 ' * 12});
        return {'contact': 9, 'card': 'REPLY'};
      case 'link':
        final t = c['text'] as String;
        final bad = t.contains('paypa1');
        return {
          'url': t.startsWith('http') ? t : 'https://$t',
          'front': bad ? 'paypa1.com.' : 'www.',
          'owner': bad ? 'evil.net' : 'example.org', //
          'warnings': [
            if (bad) {'level': 'Danger', 'reason': 'NamesABrandItIsNot', 'about': t},
          ],
        };
      case 'create_group':
        groups.add({'id': 'g1', 'name': c['name'], 'admin': true, 'members': c['members'], 'strangers': 0});
        return {'group': 'g1'};
      case 'send' || 'send_profile' || 'react' || 'edit' || 'delete' || 'read':
        return {'msg': 'm${_next++}'};
      case 'wipe':
        isSetUp = locked = hasPin = false;
        moving = null;
        chats = '';
        contacts = [];
        groups = [];
        devices = [];
        linked = false;
        kept.clear();
    }
    return <String, Object>{};
  }

  Map<String, Object?> message(
    int from,
    String id,
    String text, {
    String? group,
    String? replyTo,
    DateTime? at,
    int? vanish,
    Object? file,
    List<Object> warnings = const [],
  }) => {
    'type': 'message', 'contact': from, 'name': 'x', 'msg': id, 'text': text, 'group': group, 'reply_to': replyTo, //
    'sent_at': (at ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000, 'vanish_secs': vanish, 'file': file, 'warnings': warnings,
  };
}

class FakeMic implements Recording {
  final level = StreamController<double>.broadcast();
  final did = <String>[];
  @override
  Stream<double> get levels => level.stream;
  @override
  Future<void> pause() async => did.add('pause');
  @override
  Future<void> resume() async => did.add('resume');
  @override
  Future<void> cancel() async => did.add('cancel');
  @override
  Future<Uint8List?> finish() async {
    did.add('finish');
    return Uint8List.fromList([1, 2, 3]);
  }
}

class FakeSound implements Sound {
  final at = StreamController<Duration>.broadcast(), end = StreamController<void>.broadcast();
  final did = <String>[];
  @override
  Stream<Duration> get position => at.stream;
  @override
  Stream<void> get done => end.stream;
  @override
  Future<void> start() async => did.add('start');
  @override
  Future<void> pause() async => did.add('pause');
  @override
  Future<void> resume() async => did.add('resume');
  @override
  Future<void> seek(Duration to) async => did.add('seek');
  @override
  Future<void> dispose() async => did.add('dispose');
}
