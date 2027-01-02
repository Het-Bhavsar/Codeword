import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/route.dart';
import 'package:meshchat/chat.dart';
import 'package:meshchat/main.dart';
import 'package:meshchat/profile.dart';
import 'package:meshchat/store.dart';

import 'fake.dart';
import 'portrait.dart';

const ben = {'id': 1, 'name': 'Ben Roy', 'safety': '11111 22222'};
const tara = {'id': 2, 'name': 'Tara', 'safety': '33333 44444'};

Future<(FakePhone, ChatStore)> launch(WidgetTester tester, [void Function(FakePhone)? setUp]) async {
  tester.view
    ..physicalSize = const Size(390, 844)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final phone = FakePhone(tester)
    ..contacts = [
      {...ben},
      {...tara},
    ];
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

Ticks ticks(WidgetTester tester) => tester.widget<Ticks>(
  find.byType(Ticks).first, // The newest: the list runs upwards.
);

Future<void> pin(WidgetTester tester, String digits) async {
  for (final d in digits.split('')) {
    await tester.tap(find.text(d));
    await tester.pump();
  }
  await tester.pumpAndSettle(const Duration(milliseconds: 100), EnginePhase.sendSemanticsUpdate, const Duration(minutes: 1));
}

void main() {
  Future<void> begin(WidgetTester tester) async {
    await tester.enterText(find.byType(TextField), 'Asha');
    await tester.tap(find.text('Start'));
    await tester.pumpAndSettle();
    expect(find.text('Show your friends who you are'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
  }

  Future<void> keepKey(WidgetTester tester, FakePhone p) async {
    await tester.tap(find.text('Show my 24 words'));
    await tester.pumpAndSettle();
    final shown = [
      for (final t in tester.widgetList<Text>(find.byType(Text)))
        if (RegExp(r'^[a-z]+$').hasMatch(t.data ?? '')) t.data!,
    ];
    expect(shown.length, 24);
    await tester.tap(find.text('I wrote them down'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      final n = int.parse(RegExp(r'\d+').stringMatch(tester.widget<Text>(find.textContaining('Which word is')).data!)!);
      if (i == 1) {
        // A wrong word gets nowhere.
        final wrong = tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data!)
            .firstWhere((t) => shown.contains(t) && t != shown[n - 1]);
        await tester.tap(find.text(wrong));
        await tester.pumpAndSettle();
        expect(find.text('Which word is number $n?'), findsOneWidget);
        expect(p.recovery, null);
      }
      await tester.tap(find.text(shown[n - 1]));
      await tester.pumpAndSettle();
    }
    expect(p.recovery, shown.join(' '));
    await tester.tap(find.text('Save a copy'));
    await tester.pumpAndSettle();
    expect(p.exported, true);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
  }

  testWidgets('the first picture compares the two ways, and plays again when touched', (tester) async {
    FakePhone(tester).isSetUp = false;
    final store = ChatStore();
    await tester.pumpWidget(MeshApp(store));
    await store.begin();
    await tester.pump();
    double seen(String s) =>
        tester.widget<AnimatedOpacity>(find.ancestor(of: find.textContaining(s), matching: find.byType(AnimatedOpacity)).first).opacity;
    expect((seen('their server'), seen('a relay')), (1, 0));
    await tester.pumpAndSettle();
    expect((seen('their server'), seen('a relay')), (0, 1));
    await tester.tap(find.byType(RouteStory));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect((seen('their server'), seen('a relay')), (1, 0));
    await tester.pumpWidget(const SizedBox());
    store.dispose();
  });

  testWidgets('first start: name, PIN, Face ID and recovery key', (tester) async {
    final (p, s) = await launch(
      tester,
      (p) => p
        ..isSetUp = false
        ..contacts = []
        ..biometrics = ['Face ID'],
    );
    await begin(tester);
    await pin(tester, '123456');
    expect(find.textContaining('easy to guess'), findsOneWidget);
    await pin(tester, '482913');
    await pin(tester, '482914');
    expect(find.textContaining('did not match'), findsOneWidget);
    expect(p.hasPin, false);
    await pin(tester, '482913');
    await pin(tester, '482913');
    expect(p.pin, '482913');
    expect(p.facePin, null, reason: 'off until asked for');
    await tester.tap(find.text('Turn on Face ID'));
    await tester.pumpAndSettle();
    expect(p.facePin, '482913');
    await keepKey(tester, p);
    expect(find.text('No chats yet'), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('everything after the name can wait, and settings say what is missing', (tester) async {
    final (p, s) = await launch(
      tester,
      (p) => p
        ..isSetUp = false
        ..contacts = [],
    );
    await begin(tester);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();
    expect(find.text('No chats yet'), findsOneWidget);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Make a recovery key'));
    await tester.pumpAndSettle();
    await keepKey(tester, p);
    expect(find.text('Make a new recovery key'), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('an account comes back with the right words, and asks for a new key', (tester) async {
    final (p, s) = await launch(
      tester,
      (p) => p
        ..isSetUp = false
        ..contacts = []
        ..backup = 'file',
    );
    await tester.ensureVisible(find.textContaining('Your old account was found'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Your old account was found'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Found on this phone'), findsOneWidget);
    Future<void> go(String words) async {
      await tester.enterText(find.byType(TextField).last, words);
      await tester.pump();
      await tester.tap(find.text('Bring it back'));
      await tester.pumpAndSettle();
    }

    await go('wrong words');
    expect(find.textContaining('don’t open this file'), findsOneWidget);
    p.event({'type': 'lost_contact', 'name': 'Imran'});
    await go('the right words');
    // Pictures are not in the backup, so the new phone asks again.
    expect(find.text('Show your friends who you are'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not now'));
    await tester.pumpAndSettle();
    expect(find.textContaining('The key you just used is spent'), findsOneWidget);
    await keepKey(tester, p);
    expect(find.text('Ben Roy'), findsOneWidget);
    expect(find.textContaining('Add these people again: Imran'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Add these people again'), findsNothing);
    await end(tester, s);
  });

  testWidgets('a face opens the app, and a decoy PIN turns that off', (tester) async {
    final (p, s) = await launch(
      tester,
      (p) => p
        ..hasPin = true
        ..locked = true
        ..pin = '258013'
        ..biometrics = ['Face ID']
        ..facePin = '258013',
    );
    expect(find.text('Ben Roy'), findsOneWidget, reason: 'asked at once');
    p.refusesFace = true;
    await s.lock();
    await tester.pumpAndSettle();
    expect(find.text('Enter your PIN'), findsOneWidget);
    p.refusesFace = false;
    await tester.tap(find.byIcon(Icons.face));
    await tester.pumpAndSettle();
    expect(find.text('Ben Roy'), findsOneWidget);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Decoy PIN'));
    await tester.pumpAndSettle();
    await pin(tester, '111112');
    expect(find.text('Wrong PIN'), findsOneWidget);
    await pin(tester, '258013');
    await pin(tester, '739184');
    await pin(tester, '739184');
    expect(p.sent('set_decoy').single['pin'], '739184');
    expect(p.facePin, null);
    expect(find.textContaining('it would open your real chats'), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('a person can choose not to be told through Apple', (tester) async {
    final (p, s) = await launch(tester, (p) => p..wakes = true);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    final row = find.text('Tell me when the app is closed');
    await tester.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('not from whom'), findsOneWidget);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(p.wakes, false);
    await end(tester, s);
  });

  testWidgets('leaving locks after a minute, and not while picking a photo', (tester) async {
    final (_, s) = await launch(
      tester,
      (p) => p
        ..hasPin = true
        ..pin = '258013',
    );
    void go(AppLifecycleState a) => tester.binding.handleAppLifecycleStateChanged(a);
    Future<void> away(Duration d) async {
      go(AppLifecycleState.inactive);
      await tester.pump();
      go(AppLifecycleState.hidden);
      go(AppLifecycleState.paused);
      await tester.pump(d);
      go(AppLifecycleState.hidden);
      go(AppLifecycleState.inactive);
      go(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    }

    await s.setLockAfter(0);
    s.isPicking = true;
    await away(const Duration(seconds: 90));
    expect(s.stage, Stage.ready);
    s.isPicking = false;
    await away(const Duration(seconds: 1));
    expect(find.text('Enter your PIN'), findsOneWidget);
    await pin(tester, '258013');
    await s.setLockAfter(-1);
    await away(const Duration(hours: 5));
    expect(s.stage, Stage.ready);
    await end(tester, s);
  });

  testWidgets('too many wrong PINs show how long to wait', (tester) async {
    final (p, s) = await launch(
      tester,
      (p) => p
        ..hasPin = true
        ..locked = true
        ..pin = '258013'
        ..wait = 30,
    );
    expect(find.textContaining('Next one in'), findsOneWidget);
    await pin(tester, '258013');
    expect(p.sent('unlock'), isEmpty);
    await end(tester, s);
  });

  testWidgets('a moved account and a second key under one name both warn', (tester) async {
    final (p, s) = await launch(tester);
    await s.setChecked(1, true);
    p.event({'type': 'restored', 'contact': 1, 'name': 'Ben Roy'});
    await tester.pumpAndSettle();
    expect(s.isChecked(1), false);
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    expect(find.textContaining('moved to another phone'), findsOneWidget);
    await tester.tap(find.text('It was them'));
    await tester.pumpAndSettle();
    expect(find.textContaining('moved to another phone'), findsNothing);
    expect(s.isChecked(1), true);
    await tester.pageBack();
    p.contacts.add({'id': 7, 'name': 'tara ', 'safety': '5'});
    await s.refresh();
    await tester.pumpAndSettle();
    await tester.tap(find.text('tara '));
    await tester.pumpAndSettle();
    expect(find.textContaining('with a different key'), findsOneWidget);
    expect(s.twinOf(2), null, reason: 'the one known first is fine');
    await end(tester, s);
  });

  testWidgets('more reactions are a tap away', (tester) async {
    final (p, s) = await launch(tester);
    p.event(p.message(1, 'a', 'we won'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('we won'));
    await tester.pumpAndSettle();
    await tester.longPress(find.textContaining('we won', findRichText: true).last);
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.add).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('🎉'));
    await tester.pumpAndSettle();
    expect(p.sent('react').single['emoji'], '🎉');
    expect(find.text('🎉'), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('a message goes from waiting to delivered to read', (tester) async {
    final (p, s) = await launch(tester);
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    await type(tester, 'hello');
    expect(ticks(tester).state, MsgState.waiting);
    p.event({'type': 'sent', 'contact': 1, 'msg': 'm1'});
    await tester.pumpAndSettle();
    expect(ticks(tester).state, MsgState.sent);
    p.event({'type': 'delivered', 'contact': 1, 'msg': 'm1'});
    await tester.pumpAndSettle();
    expect(ticks(tester).state, MsgState.delivered);
    p.event({'type': 'sent', 'contact': 1, 'msg': 'm1'});
    await tester.pumpAndSettle();
    expect(ticks(tester).state, MsgState.delivered, reason: 'never back to one tick');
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
    final (p, s) = await launch(
      tester,
      (p) => p.groups = [
        {
          'id': 'g',
          'name': 'Trek',
          'admin': true,
          'members': [1, 2],
          'strangers': 0,
        },
      ],
    );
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
    final (p, s) = await launch(
      tester,
      (p) => p.groups = [
        {
          'id': 'g',
          'name': 'Trek',
          'admin': true,
          'members': [1, 2],
          'strangers': 0,
        },
      ],
    );
    await tester.tap(find.text('Trek'));
    await tester.pumpAndSettle();
    await type(tester, 'hi all');
    p.event({'type': 'delivered', 'contact': 1, 'msg': 'm1'});
    await tester.pumpAndSettle();
    expect(ticks(tester).state, MsgState.waiting);
    p.event({'type': 'sent', 'contact': 2, 'msg': 'm1'});
    await tester.pumpAndSettle();
    expect(ticks(tester).state, MsgState.sent, reason: 'one has it, and the relay holds the other one');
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
    final (p, s) = await launch(
      tester,
      (p) => p
        ..hasPin = true
        ..pin = '258013',
    );
    p.event(p.message(1, 'a', 'before'));
    await tester.pumpAndSettle();
    await s.lock();
    await tester.pumpAndSettle();
    expect(find.text('Ben Roy'), findsNothing);
    expect(s.chats, isEmpty);
    p.event(p.message(1, 'b', 'while locked'));

    await pin(tester, '111111');
    expect(find.text('Wrong PIN'), findsOneWidget);
    await pin(tester, '258013');
    expect([for (final m in s.chats.first.messages) m.text], ['before', 'while locked']);
    await end(tester, s);
  });

  testWidgets('adding someone works from either side', (tester) async {
    final (p, s) = await launch(tester);
    Future<void> paste(String code) async {
      await tester.tap(find.byTooltip('Add someone'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('They’re far away'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('They’re far away'));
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
    await tester.tap(find.text('Photos'));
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

  testWidgets('a picture and bio go to each contact once, and again if they never arrive', (tester) async {
    final (p, s) = await launch(tester);
    final face = (await tester.runAsync(() async => (await cutFace(await portrait(3)))!))!;
    expect(face.length, lessThanOrEqualTo(8800));
    await settle(tester, s.setProfile('Hills & tea', face));
    final sent = p.sent('send_profile').toList();
    final of = sent.first['of'] as int;
    expect(sent.length, 2 * of);
    for (final id in [1, 2]) {
      final parts = sent.where((c) => c['contact'] == id).toList();
      expect([for (final c in parts) ...base64Decode(c['picture'] as String)], face);
      expect(parts.map((c) => c['bio']).toSet(), {'Hills & tea'});
    }
    // Ids count up from m1, the first contact's first.
    for (var i = 1; i <= of; i++) {
      p.event({'type': 'delivered', 'contact': 1, 'msg': 'm$i'});
    }
    await tester.pumpAndSettle();
    await settle(tester, s.refresh());
    expect(p.sent('send_profile').length, 2 * of, reason: 'not again to someone who has it');
    p.event({'type': 'expired', 'contact': 2, 'msg': 'm${of + 1}'});
    await tester.pumpAndSettle();
    final again = p.sent('send_profile').skip(2 * of).toList();
    expect(again.length, of);
    expect(again.map((c) => c['contact']).toSet(), {2});
    // A new contact gets it too.
    p.contacts.add({'id': 3, 'name': 'Imran', 'safety': '5'});
    await settle(tester, s.refresh());
    expect(p.sent('send_profile').where((c) => c['contact'] == 3).length, of);
    final saved = Profile.from((jsonDecode(p.chats) as Map<String, dynamic>)['me'] as Map<String, dynamic>);
    expect(saved.bio, 'Hills & tea');
    expect(saved.picture, face);
    await end(tester, s);
  });

  testWidgets('a contact’s picture shows once every piece is there, and a bad one never does', (tester) async {
    final (p, s) = await launch(tester);
    final face = (await tester.runAsync(() async => (await cutFace(await portrait(1)))!))!;
    void piece(int revision, int part, List<int> data, {String bio = 'Climber', int of = 2, int from = 1, List<Object> warn = const []}) =>
        p.event({
          'type': 'profile', 'contact': from, 'revision': revision, 'part': part, 'of': of, 'bio': bio, //
          'picture': base64Encode(data), 'warnings': warn,
        });
    final half = face.length ~/ 2;
    piece(7, 1, face.sublist(half));
    await settle(tester);
    expect(s.profileOf(1), null);
    piece(7, 0, face.sublist(0, half));
    await settle(tester);
    expect(s.profileOf(1)!.picture, face);
    expect(s.faceOf(1)!.width, faceSize);
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ben Roy').last);
    await tester.pumpAndSettle();
    expect(find.text('Climber'), findsOneWidget);
    // An older one does not replace it.
    piece(6, 0, [], of: 1, bio: 'Old');
    await settle(tester);
    expect(s.profileOf(1)!.bio, 'Climber');
    // Something that is no JPEG shows as the plain letter.
    piece(8, 0, [1, 2, 3], of: 1, bio: 'New');
    await settle(tester);
    expect((s.profileOf(1)!.bio, s.faceOf(1)), ('New', null));
    expect(tester.takeException(), null);
    // Somebody who is not a contact is ignored.
    piece(9, 0, [], of: 1, from: 44);
    await settle(tester);
    expect(s.profileOf(44), null);
    await end(tester, s);
  });

  testWidgets('a photo is cut to a small square, and can be removed', (tester) async {
    final (p, s) = await launch(tester);
    final wide = (await tester.runAsync(() => portrait(2, 900, 500)))!;
    Uint8List? cut;
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(MaterialPageRoute<Uint8List>(builder: (_) => CutPage(wide)))
        .then((v) => cut = v);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(InteractiveViewer), const Offset(-60, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use this'));
    await settle(tester);
    expect(cut, isNotNull);
    expect((await tester.runAsync(() => openFace(cut!)))!.width, faceSize);
    await settle(tester, s.setProfile('', cut));
    await tester.pumpAndSettle();
    tester.state<NavigatorState>(find.byType(Navigator).first).push(MaterialPageRoute<void>(builder: (_) => ProfilePage(s)));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '  Tea   first ');
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove the picture'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect((s.me.bio, s.me.picture, s.myFace), ('Tea first', null, null));
    expect(find.byType(ProfilePage), findsNothing);
    final last = p.sent('send_profile').last;
    expect((last['of'], last['picture'], last['bio']), (1, '', 'Tea first'));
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
