import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/code.dart';
import 'package:meshchat/store.dart';

import 'app_test.dart' show end, launch, pin;
import 'fake.dart';

Future<void> show(WidgetTester tester, FakePhone p, String code) async {
  for (final piece in cutCode(code)) {
    p.camera!(piece);
  }
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  testWidgets('a new device joins, gets the old chats, and sends and sees everything', (tester) async {
    final (phone, store) = await launch(
      tester,
      (p) => p
        ..isSetUp = false
        ..contacts = [],
    );
    await tester.ensureVisible(find.text('Link to my phone'));
    await tester.tap(find.text('Link to my phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Scan this with your phone'), findsOneWidget);
    await tester.tap(find.text('Scan my phone'));
    await tester.pump(const Duration(milliseconds: 500));
    await show(tester, phone, 'WRONG' * 90);
    expect(find.textContaining('not the answer'), findsOneWidget);
    await show(tester, phone, 'ANSWER' * 42);
    expect(find.text('Joining your phone'), findsOneWidget);

    // What the engine does once the two are in touch.
    phone
      ..linked = true
      ..contacts = [
        {'id': 1, 'name': 'Ben Roy', 'safety': '11111 22222'},
      ];
    phone.event({'type': 'linked'});
    await tester.pumpAndSettle();
    await pin(tester, '392716');
    await pin(tester, '392716');
    expect(store.stage, Stage.ready, reason: 'no profile and no recovery key on a linked device');

    final now = DateTime.now();
    phone.event({...phone.message(1, 'n1', 'written on the phone'), 'mine': true});
    phone.event(phone.message(1, 'n2', 'new'));
    phone.event({'type': 'history', 'file': 'h'});
    final old = Chat(contact: 1)
      ..isHidden = false
      ..messages.addAll([
        Msg(
          'o1',
          from: 1,
          text: 'from last week',
          at: now.subtract(const Duration(days: 7)),
          file: Attachment('f', 'a.jpg', 'image/jpeg', 9, 5),
        ),
        Msg('n1', from: null, text: 'written on the phone', at: now),
      ]);
    phone.files[40] = utf8.encode(
      jsonEncode({
        'checked': {'1': '11111 22222'},
        'chats': [old.toJson()],
      }),
    );
    phone.event({'type': 'file', 'file': 'h', 'stored': 40});
    await tester.pumpAndSettle();
    final c = store.chatWith(contact: 1);
    expect([for (final m in c.messages) (m.text, m.isMine)], [('from last week', false), ('written on the phone', true), ('new', false)]);
    expect((c.messages.first.file!.stored, c.messages.first.file!.isElsewhere, c.unread, store.isChecked(1)), (null, true, 1, true));
    expect(phone.files, isEmpty);

    // Read, changed and answered elsewhere.
    phone.event({'type': 'read', 'contact': 1, 'to': 'n2', 'mine': true});
    phone.event({'type': 'reaction', 'contact': 1, 'to': 'n2', 'emoji': 'x', 'mine': true});
    phone.event({'type': 'edit', 'contact': 1, 'to': 'n1', 'text': 'changed', 'mine': true});
    phone.event({'type': 'edit', 'contact': 1, 'to': 'n1', 'text': 'forged'});
    // These two come before their message.
    phone.event({'type': 'delivered', 'contact': 1, 'msg': 'n3'});
    phone.event({...phone.message(1, 'n3', 'later'), 'mine': true});
    phone.event({'type': 'shared', 'data': '{"chat":"c1","vanish":3600}'});
    await tester.pumpAndSettle();
    expect((c.unread, c.find('n2')!.reactions[0], c.find('n1')!.text, c.vanish), (0, 'x', 'changed', const Duration(hours: 1)));
    expect(store.stateOf(c, c.find('n3')!), MsgState.delivered);

    await tester.tap(find.text('Add'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Add people on your main phone'), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 1));

    // A contact removed on the phone goes here too, with the chat.
    phone.contacts = [];
    phone.event({'id': 0, 'type': 'people'});
    await tester.pumpAndSettle();
    expect(phone.chats.contains('from last week'), isFalse);

    phone
      ..isSetUp = false
      ..devices = [];
    phone.event({'id': 0, 'type': 'unlinked'});
    await tester.pumpAndSettle();
    expect(find.textContaining('taken off the account'), findsOneWidget);
    await end(tester, store);
  });

  testWidgets('the main phone links a device, sends it the chats and profile, and removes it', (tester) async {
    final (phone, store) = await launch(
      tester,
      (p) => p
        ..pin = '392716'
        ..hasPin = true,
    );
    await store.setProfile('Hello', null);
    await store.send(store.chatWith(contact: 1), 'old words');
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Your devices'), 200, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.text('Your devices'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Link a device'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Link a device'));
    await tester.pumpAndSettle();
    await pin(tester, '392716');
    await show(tester, phone, 'NEWDEVICE' * 30);
    expect(find.text('Now scan this with the new device'), findsOneWidget);
    expect(phone.sent('send_profile').map((c) => c['contact']), containsAll([0, 1, 2]));
    await tester.pump(const Duration(seconds: 4));
    expect(phone.sent('send_history'), isEmpty, reason: 'not in touch yet');
    phone.devices = [
      {...phone.devices.first, 'ready': true},
    ];
    await tester.pump(const Duration(seconds: 4));
    await tester.pump(const Duration(seconds: 4));
    expect(phone.sent('send_history').single['chats'], contains('old words'));
    await tester.tap(find.text('It worked there'));
    await tester.pumpAndSettle();
    expect(find.text('Tablet'), findsOneWidget);
    await store.setHidden(store.chatWith(contact: 2), true);
    expect(jsonDecode(phone.sent('share').last['data'] as String), {'chat': 'c2', 'hidden': true});
    await tester.ensureVisible(find.text('Remove'));
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove').last);
    await tester.pumpAndSettle();
    expect(phone.sent('unlink').single['device'], 77);
    expect(find.text('Tablet'), findsNothing);
    await end(tester, store);
  });
}
