import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/chat.dart';
import 'package:meshchat/main.dart';
import 'package:meshchat/store.dart';

import 'fake.dart';

const ben = {'id': 1, 'name': 'Ben Roy', 'safety': '11111 22222'};
const tara = {'id': 2, 'name': 'Tara', 'safety': '33333 44444'};

Future<(FakePhone, ChatStore)> launch(WidgetTester tester, [void Function(FakePhone)? setUp]) async {
  tester.view
    ..physicalSize = const Size(390, 844)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final phone = FakePhone(tester)..contacts = [{...ben}, {...tara}];
  setUp?.call(phone);
  final store = ChatStore();
  await tester.pumpWidget(MeshApp(store));
  store.begin();
  await tester.pumpAndSettle();
  return (phone, store);
}

/// Stops the timer, which the test framework insists on.
Future<void> end(WidgetTester tester, ChatStore s) async {
  await tester.pumpWidget(const SizedBox());
  s.dispose();
}

Future<void> type(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField).last, text);
  await tester.pump();
  await tester.tap(find.byTooltip('Send'));
  await tester.pumpAndSettle();
}

Ticks ticks(WidgetTester tester) => tester.widget<Ticks>(find.byType(Ticks).first // The newest: the list runs upwards.
);

void main() {
  testWidgets('first start asks only for a name', (tester) async {
    final (_, s) = await launch(tester, (p) => p..isSetUp = false..contacts = []);
    await tester.enterText(find.byType(TextField), 'Asha');
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(find.text('No chats yet'), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('a message goes from waiting to delivered to read', (tester) async {
    final (p, s) = await launch(tester);
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    await type(tester, 'hello');
    expect(ticks(tester).state, MsgState.waiting);
    p.event({'type': 'delivered', 'contact': 1, 'msg': 'm1'});
    await tester.pumpAndSettle();
    expect(ticks(tester).state, MsgState.delivered);
    p.event({'type': 'read', 'contact': 1, 'msg': 'x', 'to': 'm1'});
    await tester.pumpAndSettle();
    expect(ticks(tester).state, MsgState.read);
    await type(tester, 'again');
    p.event({'type': 'expired', 'contact': 1, 'msg': 'm2'});
    await tester.pumpAndSettle();
    expect(ticks(tester).state, MsgState.failed);
    expect(p.kept, isEmpty, reason: 'stored events are acknowledged');
    await end(tester, s);
  });

  testWidgets('an arriving message counts as unread until opened, and survives a restart', (tester) async {
    final (p, s) = await launch(tester);
    p.event(p.message(1, 'a', 'are you there?'));
    await tester.pumpAndSettle();
    expect(s.chats.first.unread, 1);
    expect(p.sent('read'), isEmpty);
    await tester.tap(find.text('are you there?'));
    await tester.pumpAndSettle();
    expect(s.chats.first.unread, 0);
    expect(p.sent('read').single['to'], 'a');
    p.event(p.message(1, 'b', 'hello??'));
    await tester.pumpAndSettle();
    expect(p.sent('read').last['to'], 'b');
    await end(tester, s);

    final again = ChatStore();
    await again.begin();
    await tester.pump();
    expect([for (final m in again.chats.first.messages) m.text], ['are you there?', 'hello??']);
    again.dispose();
  });

  testWidgets('only the writer can edit or delete a message', (tester) async {
    final (p, s) = await launch(tester, (p) => p.groups = [
      {'id': 'g', 'name': 'Trek', 'admin': true, 'members': [1, 2], 'strangers': 0},
    ]);
    p.event(p.message(1, 'a', 'meet at 5', group: 'g'));
    p.event({'type': 'edit', 'contact': 2, 'msg': 'x', 'group': 'g', 'to': 'a', 'text': 'meet at 9'});
    p.event({'type': 'delete', 'contact': 2, 'msg': 'y', 'group': 'g', 'to': 'a'});
    await tester.pumpAndSettle();
    final m = s.chatWith(group: 'g').messages.single;
    expect((m.text, m.edited, m.deleted), ('meet at 5', false, false));
    p.event({'type': 'edit', 'contact': 1, 'msg': 'z', 'group': 'g', 'to': 'a', 'text': 'meet at 6'});
    await tester.pumpAndSettle();
    expect((m.text, m.edited), ('meet at 6', true));
    p.event({'type': 'delete', 'contact': 1, 'msg': 'w', 'group': 'g', 'to': 'a'});
    await tester.pumpAndSettle();
    expect((m.text, m.deleted), ('', true));
    await end(tester, s);
  });

  testWidgets('a group message is delivered once everyone has it', (tester) async {
    final (p, s) = await launch(tester, (p) => p.groups = [
      {'id': 'g', 'name': 'Trek', 'admin': true, 'members': [1, 2], 'strangers': 0},
    ]);
    await tester.tap(find.text('Trek'));
    await tester.pumpAndSettle();
    await type(tester, 'hi all');
    p.event({'type': 'delivered', 'contact': 1, 'msg': 'm1'});
    await tester.pumpAndSettle();
    expect(ticks(tester).state, MsgState.waiting);
    p.event({'type': 'delivered', 'contact': 2, 'msg': 'm1'});
    await tester.pumpAndSettle();
    expect(ticks(tester).state, MsgState.delivered);
    await end(tester, s);
  });

  testWidgets('long press reacts, replies, edits and deletes', (tester) async {
    final (p, s) = await launch(tester);
    p.event(p.message(1, 'a', 'lunch?'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('lunch?'));
    await tester.pumpAndSettle();
    Future<void> menu(String text, String action) async {
      await tester.longPress(find.textContaining(text, findRichText: true).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(action).last);
      await tester.pumpAndSettle();
    }

    await menu('lunch?', '👍');
    expect(p.sent('react').single, containsPair('emoji', '👍'));
    await menu('lunch?', 'Reply');
    await type(tester, 'yes');
    expect(p.sent('send').single['to'], 'a');
    await menu('yes', 'Edit');
    await type(tester, 'yes, at 1');
    expect(p.sent('edit').single['text'], 'yes, at 1');
    await menu('yes, at 1', 'Delete for everyone');
    expect(p.sent('delete').length, 1);
    expect(find.textContaining('Message deleted', findRichText: true), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('disappearing messages go after they are read', (tester) async {
    final (p, s) = await launch(tester);
    p.event(p.message(1, 'a', 'secret', vanish: 60));
    await tester.pumpAndSettle();
    final c = s.chats.first;
    await s.sweep(DateTime.now().add(const Duration(days: 2)));
    expect(c.messages.length, 1, reason: 'not read yet');
    await tester.tap(find.text('secret'));
    await tester.pumpAndSettle();
    await s.sweep(DateTime.now().add(const Duration(seconds: 50)));
    expect(c.messages.length, 1);
    await s.sweep(DateTime.now().add(const Duration(seconds: 61)));
    expect(c.messages, isEmpty);
    expect(p.chats, isNot(contains('secret')));
    await end(tester, s);
  });

  testWidgets('a lock hides everything, and what arrived comes after unlocking', (tester) async {
    final (p, s) = await launch(tester, (p) => p..hasPin = true..pin = '2580');
    p.event(p.message(1, 'a', 'before'));
    await tester.pumpAndSettle();
    await s.lock();
    await tester.pumpAndSettle();
    expect(find.text('Ben Roy'), findsNothing);
    expect(s.chats, isEmpty);
    p.event(p.message(1, 'b', 'while locked'));

    Future<void> pin(String digits) async {
      for (final d in digits.split('')) {
        await tester.tap(find.text(d));
        await tester.pump();
      }
      await tester.tap(find.byIcon(Icons.arrow_forward));
      await tester.pumpAndSettle();
    }

    await pin('1111');
    expect(find.text('Wrong PIN'), findsOneWidget);
    await pin('2580');
    expect([for (final m in s.chats.first.messages) m.text], ['before', 'while locked']);
    await end(tester, s);
  });

  testWidgets('adding someone works from either side', (tester) async {
    final (p, s) = await launch(tester);
    Future<void> paste(String code) async {
      await tester.tap(find.byTooltip('Add someone'));
      await tester.pumpAndSettle();
      p.clipboard = code;
      await tester.scrollUntilVisible(find.byTooltip('Paste'), 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(find.byTooltip('Paste'));
      await tester.pumpAndSettle();
    }

    await paste('nonsense');
    expect(find.textContaining('That code did not work'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await paste('INVITE');
    expect(find.textContaining('Zoya is added. Now send this answer'), findsOneWidget);
    await tester.tap(find.text('Copy the answer'));
    await tester.pump();
    expect(p.clipboard, 'REPLY');
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await paste('ANSWER');
    expect(find.byType(ChatPage), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('photos are refused offline and text is not', (tester) async {
    final (p, s) = await launch(tester, (p) => p.online = false);
    expect(find.textContaining('No internet'), findsOneWidget);
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Attach'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Photo'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Photos need the internet'), findsOneWidget);
    await type(tester, 'text is fine');
    expect(p.sent('send').length, 1);
    await end(tester, s);
  });

  testWidgets('people in range float, can be thrown, and open on a tap', (tester) async {
    final (p, s) = await launch(tester, (p) => p.nearby = [1]);
    expect(find.text('Near you'), findsOneWidget);
    expect(find.text('In range'), findsOneWidget);
    final home = tester.getCenter(find.text('Ben Roy'));
    final g = await tester.startGesture(home);
    await g.moveBy(const Offset(40, 50));
    await tester.pump(const Duration(milliseconds: 16));
    await g.moveBy(const Offset(40, 50));
    await tester.pump(const Duration(milliseconds: 16));
    expect((tester.getCenter(find.text('Ben Roy')) - home).distance, greaterThan(40));
    await g.up();
    await tester.pumpAndSettle();
    expect(find.byType(ChatPage), findsNothing, reason: 'a throw is not a tap');
    expect((tester.getCenter(find.text('Ben Roy')) - home).distance, lessThan(9), reason: 'drifts back');
    p.event(p.message(1, 'a', 'hey'));
    await tester.pumpAndSettle();
    expect(find.text('1 new'), findsOneWidget);
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    expect(find.byType(ChatPage), findsOneWidget);
    // Out of range they are back in the list.
    await tester.pageBack();
    p.nearby = [];
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('Chats'), findsOneWidget);
    expect(find.text('Ben Roy'), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('a swipe from the left edge closes a chat, and a short one does not', (tester) async {
    final (_, s) = await launch(tester);
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    await tester.timedDragFrom(const Offset(5, 400), const Offset(60, 0), const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.byType(ChatPage), findsOneWidget);
    await tester.timedDragFrom(const Offset(5, 400), const Offset(280, 0), const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.byType(ChatPage), findsNothing);
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    expect(find.byType(ChatPage), findsOneWidget, reason: 'touches work again');
    await end(tester, s);
  });

  testWidgets('a tap shows how a message travelled', (tester) async {
    final (p, s) = await launch(tester);
    p.event(p.message(1, 'a', 'over the air')..['via'] = 'bluetooth');
    await tester.pumpAndSettle();
    await tester.tap(find.text('over the air'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('over the air', findRichText: true).last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Came over Bluetooth'), findsOneWidget);
    await type(tester, 'got it');
    p.event({'type': 'delivered', 'contact': 1, 'msg': s.chats.first.last!.id, 'via': 'internet'});
    await tester.pumpAndSettle();
    expect(find.text('Delivered'), findsOneWidget);
    await tester.tap(find.textContaining('got it', findRichText: true).last);
    await tester.pumpAndSettle();
    expect(find.textContaining('receipt came over the internet'), findsOneWidget);
    expect(find.textContaining('Came over Bluetooth'), findsNothing);
    await end(tester, s);
  });

  testWidgets('a compared safety number lasts until the number changes', (tester) async {
    final (p, s) = await launch(tester);
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('We compared it, it matches'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Checked.'), findsOneWidget);
    expect((s.isChecked(1), s.isChecked(2)), (true, false));
    await end(tester, s);
    final again = ChatStore();
    await again.begin();
    await tester.pump();
    expect(again.isChecked(1), true);
    again.dispose();
    p.contacts[0]['safety'] = '99999 88888';
    final changed = ChatStore();
    await changed.begin();
    await tester.pump();
    expect(changed.isChecked(1), false);
    changed.dispose();
  });

  testWidgets('everything works with motion turned off and text at twice the size', (tester) async {
    tester.platformDispatcher
      ..accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true)
      ..textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final (p, s) = await launch(tester, (p) => p.nearby = [1]);
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    await type(tester, 'hello');
    p.event(p.message(1, 'a', 'hi there'));
    await tester.pumpAndSettle();
    expect(find.textContaining('hi there', findRichText: true), findsWidgets);
    await tester.pageBack();
    await tester.pumpAndSettle();
    for (final page in ['Add someone', 'New group', 'Settings']) {
      await tester.tap(find.byTooltip(page));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
    await end(tester, s);
  });

  testWidgets('wiping goes back to the start', (tester) async {
    final (p, s) = await launch(tester);
    await s.wipe();
    await tester.pumpAndSettle();
    expect(find.text('Your name'), findsOneWidget);
    expect(p.chats, isEmpty);
    await end(tester, s);
  });

  test('a saved chat reads back the same', () {
    final c = Chat(contact: 3)..vanish = const Duration(hours: 1);
    c.messages.add(
      Msg('a', from: 3, text: 'x', at: DateTime(2027), replyTo: 'z', file: Attachment('f', 'n', 'image/png', 5, 7), vanish: c.vanish)
        ..reactions = {0: '👍'}
        ..warnings = ['Danger: Program (a.exe)']
        ..edited = true,
    );
    final j = jsonEncode(c.toJson());
    expect(jsonEncode(Chat.from(jsonDecode(j) as Map<String, dynamic>).toJson()), j);
  });
}
