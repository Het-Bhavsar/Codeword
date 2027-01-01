import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Stands in for the phone side: answers commands and sends events.
class FakePhone {
  FakePhone(WidgetTester tester) {
    final m = tester.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('mesh_ble'), _call);
    m.setMockStreamHandler(
      const EventChannel('mesh_ble/events'),
      MockStreamHandler.inline(onListen: (_, s) {
        _sink = s;
      }, onCancel: (_) {
        _sink = null;
      }),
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
  String? relay = 'https://relay.example';
  String pin = '', chats = '';
  List<Map<String, Object?>> contacts = [], groups = [];
  List<int> nearby = [];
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
      case 'openFile':
        return files[call.arguments as int];
      case 'deleteFile':
        files.remove(call.arguments as int);
      case 'sendFile':
        final [String json, Uint8List data] = call.arguments as List;
        commands.add(jsonDecode(json) as Map<String, dynamic>);
        files[_next] = data;
        return jsonEncode({'ok': {'msg': 'm$_next', 'stored': _next++}});
      case 'command':
        final c = jsonDecode(call.arguments as String) as Map<String, dynamic>;
        commands.add(c);
        final r = _run(c);
        return jsonEncode(r is String ? {'error': r} : {'ok': r});
    }
    return null;
  }

  Object _run(Map<String, dynamic> c) {
    final cmd = c['cmd'] as String;
    if (locked && !const ['status', 'unlock', 'wipe'].contains(cmd)) return 'Locked';
    switch (cmd) {
      case 'pending':
        return kept;
      case 'ack':
        kept.removeWhere((e) => (e['id']! as int) <= (c['up_to'] as int));
      case 'contacts':
        return contacts;
      case 'groups':
        return groups;
      case 'status':
        return {
          'links': nearby.length, 'carrying': 0, 'locked': locked, 'has_pin': hasPin, //
          'relay': relay, 'online': online, 'nearby': nearby,
        };
      case 'load_chats':
        return {'chats': chats};
      case 'save_chats':
        chats = c['chats'] as String;
      case 'set_pin':
        pin = c['pin'] as String;
        hasPin = true;
      case 'lock':
        locked = true;
      case 'unlock':
        if (c['pin'] != pin) return 'WrongPin';
        locked = false;
      case 'invite':
        return {'card': 'MYCODE' * 42};
      case 'finish':
        if (c['card'] != 'ANSWER') return 'BadCard';
        contacts.add({'id': 9, 'name': 'Zoya', 'safety': '12345 ' * 12});
        return {'contact': 9};
      case 'accept':
        if (c['card'] != 'INVITE') return 'BadCard';
        contacts.add({'id': 9, 'name': 'Zoya', 'safety': '12345 ' * 12});
        return {'contact': 9, 'card': 'REPLY'};
      case 'create_group':
        groups.add({'id': 'g1', 'name': c['name'], 'admin': true, 'members': c['members'], 'strangers': 0});
        return {'group': 'g1'};
      case 'send' || 'react' || 'edit' || 'delete' || 'read':
        return {'msg': 'm${_next++}'};
      case 'wipe':
        isSetUp = locked = hasPin = false;
        chats = '';
        contacts = [];
        groups = [];
        kept.clear();
    }
    return <String, Object>{};
  }

  Map<String, Object?> message(int from, String id, String text, {String? group, String? replyTo, DateTime? at, int? vanish, Object? file, List<Object> warnings = const []}) => {
    'type': 'message', 'contact': from, 'name': 'x', 'msg': id, 'text': text, 'group': group, 'reply_to': replyTo, //
    'sent_at': (at ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000, 'vanish_secs': vanish, 'file': file, 'warnings': warnings,
  };
}
