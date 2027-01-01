import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mesh_ble_example/main.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('setting up, then sending and receiving', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final sent = <String>[];
    var locked = false;
    late MockStreamHandlerEventSink sink;
    messenger.setMockMethodCallHandler(const MethodChannel('mesh_ble'), (call) async {
      switch (call.method) {
        case 'isSetUp':
          return false;
        case 'askPermissions':
          return true;
        case 'command':
          final c = jsonDecode(call.arguments as String) as Map<String, dynamic>;
          if (c['cmd'] == 'send') sent.add('${c['group'] ?? ''}${c['text']}');
          if (c['cmd'] == 'lock') locked = true;
          if (c['cmd'] == 'unlock') locked = false;
          return jsonEncode({
            'ok': switch (c['cmd']) {
              'pending' => <Object>[],
              'contacts' => [{'id': 1, 'name': 'Ben', 'safety': '1'}],
              'groups' => [
                {'id': 'g1', 'name': 'Trek', 'admin': true, 'members': [1], 'strangers': 0},
              ],
              'status' => {'links': 1, 'carrying': 0, 'locked': locked, 'has_pin': true, 'relay': null, 'online': true, 'nearby': <int>[]},
              'send' => {'msg': 'abc'},
              _ => <String, Object>{},
            },
          });
      }
      return null;
    });
    messenger.setMockStreamHandler(
      const EventChannel('mesh_ble/events'),
      MockStreamHandler.inline(onListen: (_, s) { sink = s; }),
    );

    await tester.pumpWidget(const MaterialApp(home: TestPage()));
    await tester.enterText(find.byType(TextField), 'Asha');
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(find.text('1 phones connected, carrying 0 messages'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.tap(find.text('Send to Ben'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'all');
    await tester.tap(find.text('Send to Trek'));
    await tester.pumpAndSettle();
    expect(sent, ['hello', 'g1all']);

    sink.success(jsonEncode({
      'id': 1, 'type': 'message', 'contact': 1, 'name': 'Ben', 'msg': 'x', 'text': 'hi back',
      'sent_at': 1800000000, 'vanish_secs': null, 'warnings': <Object>[],
    }));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ben: hi back'), findsOneWidget);

    await tester.tap(find.text('Lock'));
    await tester.pumpAndSettle();
    expect(find.textContaining('hi back'), findsNothing);
    expect(find.text('Send to Ben'), findsNothing);
    await tester.enterText(find.byType(TextField), '2468');
    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();
    expect(find.text('Send to Ben'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
