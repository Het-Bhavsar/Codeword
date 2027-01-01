import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/store.dart';

import 'app_test.dart' show end, launch;
import 'fake.dart';

void main() {
  setUp(() => ChatStore.nameServer = 'https://names.example');
  tearDown(() => ChatStore.nameServer = '');

  Future<void> tap(WidgetTester t, String text) async {
    await t.ensureVisible(find.text(text).last);
    await t.pumpAndSettle();
    await t.tap(find.text(text).last);
    await t.pump();
  }

  Future<void> news(WidgetTester t, FakePhone p, String what, [String name = '', bool changed = false]) async {
    p.nameNews(what, name, changed);
    await t.pumpAndSettle();
  }

  Future<void> toFind(WidgetTester t) async {
    await t.tap(find.byTooltip('Add someone'));
    await t.pumpAndSettle();
    await tap(t, 'By username');
    await t.pumpAndSettle();
  }

  testWidgets('without a server there is no sign of usernames', (tester) async {
    ChatStore.nameServer = '';
    final (_, s) = await launch(tester);
    await tester.tap(find.byTooltip('Add someone'));
    await tester.pumpAndSettle();
    expect(find.text('By username'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Username', skipOffstage: false), findsNothing);
    await end(tester, s);
  });

  testWidgets('finding someone and asking them', (tester) async {
    final (p, s) = await launch(tester);
    await toFind(tester);
    await tester.enterText(find.byType(TextField), '@Noor');
    await tap(tester, 'Find');
    await tester.pumpAndSettle();
    expect(find.textContaining('3 to 20 letters'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Noor.5127');
    await tap(tester, 'Find');
    expect(p.sent('name_find').last['name'], 'noor.5127');
    await news(tester, p, 'nobody', 'noor.5127');
    expect(find.textContaining('Nobody has that'), findsOneWidget);
    await tap(tester, 'Find');
    await news(tester, p, 'found', 'noor.5127');
    expect(find.textContaining('Anyone can pick any username'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'see evil.com');
    await tap(tester, 'Ask to chat');
    await tester.pumpAndSettle();
    expect(find.textContaining('No links'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Hi from the bus');
    await tap(tester, 'Ask to chat');
    await news(tester, p, 'sent', 'noor.5127');
    expect(find.text('Request sent'), findsOneWidget);
    await tap(tester, 'OK');
    await tester.pumpAndSettle();
    p.contacts.add({'id': 9, 'name': 'Noor', 'safety': '12345 ' * 12});
    await news(tester, p, 'accepted', 'noor.5127');
    expect(find.text('Noor'), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('other keys than last time are pointed out', (tester) async {
    final (p, s) = await launch(tester);
    await toFind(tester);
    await tester.enterText(find.byType(TextField), 'noor.5127');
    await tap(tester, 'Find');
    await news(tester, p, 'found', 'noor.5127', true);
    expect(find.textContaining('different keys than last time'), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('no answer from the server ends the wait', (tester) async {
    final (_, s) = await launch(tester);
    await toFind(tester);
    await tester.enterText(find.byType(TextField), 'noor.5127');
    await tap(tester, 'Find');
    await tester.pump(const Duration(seconds: 41));
    await tester.pumpAndSettle();
    expect(find.textContaining('No internet'), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('reserving, a warning about it, and giving it up', (tester) async {
    final (p, s) = await launch(tester);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tap(tester, 'Username');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'asha.2741');
    await tap(tester, 'Reserve it');
    await news(tester, p, 'taken', 'asha.2741');
    expect(find.textContaining('Someone has that one'), findsOneWidget);
    await tap(tester, 'Reserve it');
    p.myName = 'asha.2741';
    await news(tester, p, 'reserved', 'asha.2741');
    expect(find.text('@asha.2741'), findsOneWidget);
    p.nameWrong = true;
    await news(tester, p, 'wrong', 'asha.2741');
    expect(find.textContaining('keys for your name that are not yours'), findsOneWidget);
    p.nameWrong = false;
    await tap(tester, 'Give it up');
    await tester.pumpAndSettle();
    await tap(tester, 'Give it up');
    await tester.pump(const Duration(milliseconds: 500));
    expect(p.sent('name_release').length, 1);
    p.myName = null;
    await news(tester, p, 'released', 'asha.2741');
    expect(find.text('Let people find you'), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('someone who asks waits for a yes or a no', (tester) async {
    final (p, s) = await launch(tester);
    p.asked = [
      {'id': 'aa', 'name': 'Noor', 'text': 'Hi from the bus', 'at': 0},
      {'id': 'bb', 'name': 'Dev', 'text': '', 'at': 0},
    ];
    await news(tester, p, 'asked');
    await tap(tester, '2 people want to chat');
    await tester.pumpAndSettle();
    expect(find.text('Hi from the bus'), findsOneWidget);
    await tap(tester, 'No');
    await tester.pumpAndSettle();
    expect(p.sent('name_decline').single['id'], 'bb');
    await tap(tester, 'Say yes');
    await tester.pumpAndSettle();
    expect(p.sent('name_accept').single['id'], 'aa');
    expect(s.contacts[9]?.name, 'Noor');
    expect(find.text('Wants to chat'), findsNothing);
    await end(tester, s);
  });
}
