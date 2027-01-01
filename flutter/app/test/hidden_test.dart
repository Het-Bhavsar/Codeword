import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/home.dart';
import 'package:meshchat/people.dart';
import 'package:meshchat/store.dart';

import 'app_test.dart' show end, launch, pin;

Future<void> pull(WidgetTester tester, {Duration hold = const Duration(milliseconds: 1100)}) async {
  final g = await tester.startGesture(const Offset(200, 420));
  for (var i = 0; i < 20; i++) {
    await g.moveBy(const Offset(0, 15));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await tester.pump(hold);
  await g.up();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a pinned chat stays on top, also after a restart', (tester) async {
    final (phone, store) = await launch(tester);
    phone.event(phone.message(2, 'x1', 'older', at: DateTime.now().subtract(const Duration(hours: 2))));
    phone.event(phone.message(1, 'x2', 'newer'));
    await tester.pumpAndSettle();
    List<String> order() => [for (final c in store.chats) store.titleOf(c)];
    expect(order(), ['Ben Roy', 'Tara']);
    await tester.longPress(find.text('Tara'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pin Tara to the top'));
    await tester.pumpAndSettle();
    expect(order(), ['Tara', 'Ben Roy']);
    expect(tester.getTopLeft(find.text('Tara')).dy, lessThan(tester.getTopLeft(find.text('Ben Roy')).dy));
    final again = ChatStore();
    await again.begin();
    expect(again.chats.first.isPinned, true);
    again.dispose();
    await tester.longPress(find.text('Tara'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unpin Tara'));
    await tester.pumpAndSettle();
    expect(order(), ['Ben Roy', 'Tara']);
    await end(tester, store);
  });

  testWidgets('a hidden chat leaves no trace until the list is pulled, held and unlocked', (tester) async {
    final (phone, store) = await launch(
      tester,
      (p) => p
        ..pin = '123456'
        ..hasPin = true
        ..nearby = [1],
    );
    final ben = store.chatWith(contact: 1);
    phone.event(phone.message(1, 'x1', 'our secret'));
    await tester.pumpAndSettle();
    await store.setHidden(ben, true);
    await tester.pumpAndSettle();
    expect(find.text('Ben Roy'), findsNothing);
    expect(find.textContaining('our secret'), findsNothing);
    expect(store.people.map((c) => c.name), ['Tara']);

    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'secret');
    await tester.pumpAndSettle();
    expect(find.text('Nothing found'), findsOneWidget);
    await tester.tap(find.byTooltip('Stop searching'));
    await tester.pumpAndSettle();

    await pull(tester, hold: const Duration(milliseconds: 100));
    expect(find.text('Your PIN'), findsNothing, reason: 'a normal pull does nothing');
    await pull(tester);
    expect(find.text('Your PIN'), findsOneWidget);
    await pin(tester, '000000');
    expect(find.byType(HiddenPage), findsNothing);
    await pin(tester, '123456');
    expect(find.byType(HiddenPage), findsOneWidget);
    expect(find.text('Ben Roy'), findsOneWidget);

    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
    expect(find.textContaining('our secret'), findsOneWidget);
    // Leaving the app, even for a moment, closes it all.
    store.left();
    await store.returned();
    await tester.pumpAndSettle();
    expect(find.byType(HomePage), findsOneWidget);
    expect(find.textContaining('our secret'), findsNothing);
    expect(find.text('Ben Roy'), findsNothing);
    await end(tester, store);

    // It is still hidden after a restart.
    final again = ChatStore();
    await tester.runAsync(() => Future<void>.value());
    again.begin();
    await tester.pumpAndSettle();
    expect(again.chats.map(again.titleOf), ['Tara']);
    expect(again.hiddenChats, isEmpty);
    again.dispose();
  });

  testWidgets('hiding needs a PIN, a face opens the list, and an empty one looks the same', (tester) async {
    final (phone, store) = await launch(tester);
    final tara = store.chatWith(contact: 2);
    tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(builder: (_) => InfoPage(store, tara)));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Hide this chat'), 300, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(find.text('Hide this chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hide this chat'));
    await tester.pumpAndSettle();
    expect(tara.isHidden, isFalse);
    expect(find.textContaining('Set a PIN'), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle(const Duration(seconds: 1));

    phone
      ..pin = '123456'
      ..hasPin = true
      ..biometrics = ['Face ID', true]
      ..facePin = '123456';
    store.status = await store.mesh.status();
    store.biometrics = await store.mesh.biometrics();
    await pull(tester);
    expect(find.textContaining('No hidden chats'), findsOneWidget);
    await end(tester, store);
  });
}
