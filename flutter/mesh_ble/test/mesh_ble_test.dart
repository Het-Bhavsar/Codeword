import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesh_ble/mesh_ble.dart';

Map<String, Object?> message(int id, String text) => {
  'id': id, 'type': 'message', 'contact': 1, 'name': 'Asha', 'msg': 'm$id', 'text': text,
  'sent_at': 1800000000, 'vanish_secs': null, 'group': null, 'warnings': <Object>[],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const methods = MethodChannel('mesh_ble');
  const events = EventChannel('mesh_ble/events');
  final commands = <Map<String, dynamic>>[];
  var sentFile = 0;
  late MockStreamHandlerEventSink sink;
  Object? Function(Map<String, dynamic>) answer = (_) => {'ok': {}};

  setUp(() {
    commands.clear();
    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'start') throw PlatformException(code: 'Damaged');
      if (call.method == 'openFile') return Uint8List.fromList([7, 7]);
      var json = call.arguments;
      if (call.method == 'sendFile') {
        sentFile = ((json as List)[1] as Uint8List).length;
        json = json[0];
      }
      final c = jsonDecode(json as String) as Map<String, dynamic>;
      commands.add(c);
      return jsonEncode(answer(c));
    });
    messenger.setMockStreamHandler(events, MockStreamHandler.inline(onListen: (_, s) { sink = s; }));
  });

  test('the backlog comes first and nothing is lost or repeated', () async {
    answer = (c) {
      // These arrive while the backlog is being read.
      sink.success(jsonEncode(message(2, 'two')));
      sink.success(jsonEncode(message(3, 'three')));
      return {'ok': [message(1, 'one'), message(2, 'two')]};
    };
    final got = <String>[];
    final sub = MeshBle.instance.events().listen((e) {
      if (e is MeshMessage) got.add(e.text);
    });
    await pumpEventQueue();
    sink.success(jsonEncode(message(4, 'four')));
    sink.success(jsonEncode({'id': 0, 'type': 'something new'}));
    sink.success(jsonEncode(message(5, 'five')));
    await pumpEventQueue();
    expect(got, ['one', 'two', 'three', 'four', 'five']);
    await sub.cancel();
  });

  test('what arrived while locked comes after the PIN', () async {
    var locked = true;
    answer = (c) => switch (c['cmd']) {
      'pending' when locked => {'error': 'Locked'},
      'pending' => {'ok': [message(1, 'sealed')]},
      _ => {'ok': <String, Object>{}},
    };
    final got = <MeshEvent>[];
    final sub = MeshBle.instance.events().listen(got.add);
    await pumpEventQueue();
    sink.success(jsonEncode({'id': 0, 'type': 'locked_message'}));
    await pumpEventQueue();
    expect(got.single, isA<MeshLockedMessage>());
    locked = false;
    await MeshBle.instance.unlock('2468');
    await pumpEventQueue();
    sink.success(jsonEncode(message(2, 'live')));
    await pumpEventQueue();
    expect(got.skip(1).map((e) => (e as MeshMessage).text), ['sealed', 'live']);
    await sub.cancel();
  });

  test('files and groups', () async {
    answer = (_) => {'ok': <Object>[]};
    final got = <MeshEvent>[];
    final sub = MeshBle.instance.events().listen(got.add);
    await pumpEventQueue();
    sink.success(jsonEncode({
      ...message(1, 'view'), 'group': 'g1', 'file': {'id': 'f1', 'name': 'hill.jpg', 'mime': 'image/jpeg', 'size': 5},
    }));
    sink.success(jsonEncode({
      'id': 2, 'type': 'file', 'file': 'f1', 'name': 'hill.jpg', 'mime': 'image/jpeg', 'stored': 2, 'warnings': <Object>[],
    }));
    sink.success(jsonEncode({'id': 3, 'type': 'group', 'group': 'g1'}));
    await pumpEventQueue();
    final m = got[0] as MeshMessage;
    final f = got[1] as MeshFileReady;
    expect((m.group, m.file!.id, m.file!.size), ('g1', f.fileId, 5));
    expect((got[2] as MeshGroupChanged).group, 'g1');
    expect(await MeshBle.instance.openFile(f.stored), [7, 7]);
    answer = (_) => {'ok': {'msg': 'abc', 'stored': 9}};
    final sent = await MeshBle.instance.sendFile(Uint8List(3), group: 'g1', name: 'a', mime: 'b');
    expect((sent.messageId, sent.stored, sentFile), ('abc', 9, 3));
    expect(commands.last, {'cmd': 'send_file', 'group': 'g1', 'name': 'a', 'mime': 'b', 'caption': ''});
    await sub.cancel();
  });

  test('sending passes the text and returns the id', () async {
    answer = (_) => {'ok': {'msg': 'abc'}};
    expect(await MeshBle.instance.send(1, 'hi', vanishAfter: const Duration(minutes: 1)), 'abc');
    expect(commands.single, {'cmd': 'send', 'contact': 1, 'text': 'hi', 'vanish_secs': 60});
  });

  test('errors from the engine and the phone are both MeshExceptions', () async {
    answer = (_) => {'error': 'BadCard'};
    final bad = throwsA(isA<MeshException>().having((e) => e.code, 'code', 'BadCard'));
    expect(MeshBle.instance.accept('x'), bad);
    final damaged = throwsA(isA<MeshException>().having((e) => e.code, 'code', 'Damaged'));
    expect(MeshBle.instance.start('x'), damaged);
  });
}
