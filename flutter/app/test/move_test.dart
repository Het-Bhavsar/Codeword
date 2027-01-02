import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/store.dart';

import 'app_test.dart' show end, launch;
import 'devices_test.dart' show show;
import 'fake.dart';

Future<void> moment(WidgetTester t, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 250));
  }
}

Future<void> tap(WidgetTester t, String s) async {
  await t.ensureVisible(find.text(s));
  await t.pump();
  await t.tap(find.text(s));
  await moment(t);
}

void main() {
  /// Up to the code that the new phone has to scan.
  Future<(FakePhone, ChatStore)> offer(WidgetTester t) async {
    final old = Chat(contact: 1)
      ..messages.add(Msg('o1', from: 1, text: 'hi', at: DateTime.now(), file: Attachment('f', 'a.jpg', 'image/jpeg', 9, 5)));
    final (phone, store) = await launch(
      t,
      (p) => p
        ..hasPin = true
        ..pin = '482913'
        ..files[5] = Uint8List(9)
        ..files[77] = Uint8List(3)
        ..chats = jsonEncode({
          'look': 'system',
          'chats': [old.toJson()],
        }),
    );
    await t.tap(find.byTooltip('Settings'));
    await moment(t);
    await t.scrollUntilVisible(find.text('Move to a new phone'), 300, scrollable: find.byType(Scrollable).first);
    await tap(t, 'Move to a new phone');
    await tap(t, 'Start');
    for (final d in '482913'.split('')) {
      await t.tap(find.text(d));
      await t.pump();
    }
    await moment(t);
    await show(t, phone, 'mesh1:${'x' * 200}');
    expect(find.textContaining('not a new phone’s code'), findsOneWidget);
    await show(t, phone, 'move1:${'N' * 43}');
    expect(find.text('Now scan this with the new phone'), findsOneWidget);
    return (phone, store);
  }

  testWidgets('the old phone sends every file, can stop until the end, and erases itself', (t) async {
    final (phone, store) = await offer(t);
    expect(phone.awake, true);
    phone.move('old', 'ready');
    await moment(t);
    expect(store.stage, Stage.leaving);
    expect(phone.sent('move_begin').single['bytes'], 9);
    expect([for (final c in phone.sent('move_file')) c['number']], [5, 77], reason: 'also what was not shown yet');
    expect(phone.sent('move_finish').length, 1);
    store.left();
    await t.pump(const Duration(minutes: 2));
    expect(store.stage, Stage.leaving, reason: 'locking now would break it off');
    expect(find.textContaining('Nothing has come through'), findsOneWidget);

    await tap(t, 'Cancel');
    expect((store.stage, phone.moving, phone.awake), (Stage.ready, null, false));
    expect(store.chatWith(contact: 1).messages.single.text, 'hi');

    phone.move('old', 'last');
    await end(t, store);
    final again = ChatStore();
    phone.locked = true;
    await again.begin();
    expect(again.stage, Stage.leaving, reason: 'after a restart too, without the PIN');
    phone.move('old', 'sent');
    await t.pump(const Duration(seconds: 2));
    phone.isSetUp = false;
    phone.broken = true;
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    expect((again.stage, again.problem), (Stage.welcome, 'Moved'));
    again.dispose();
  });

  testWidgets('an offer that is left or runs out changes nothing', (t) async {
    final (phone, store) = await offer(t);
    phone.moving = null;
    await moment(t);
    expect(find.text('This code ran out'), findsOneWidget);
    await tap(t, 'Back');
    expect((store.stage, phone.awake), (Stage.ready, false));
    await end(t, store);
  });

  testWidgets('a new phone that was cut off starts over, and one past the last step goes on', (t) async {
    final (phone, store) = await launch(t, (p) => p..isSetUp = false);
    await t.ensureVisible(find.text('Move from my old phone'));
    await tap(t, 'Move from my old phone');
    expect(find.text('Scan this with your old phone'), findsOneWidget);
    await tap(t, 'Scan my old phone');
    await show(t, phone, 'WRONG' * 30);
    expect(find.textContaining('not the answer'), findsOneWidget);
    await show(t, phone, 'move2:${'O' * 130}');
    phone.move('new', 'moving', done: 3 << 20, total: 12 << 20);
    await moment(t);
    expect(find.text('3.0 of 12 MB. Keep Codeword open on both phones.'), findsOneWidget);
    await end(t, store);

    phone.moving = null;
    final again = ChatStore();
    await again.begin();
    expect((again.stage, phone.isSetUp), (Stage.welcome, false));
    again.dispose();

    phone
      ..isSetUp = true
      ..move('new', 'last');
    final third = ChatStore();
    await third.begin();
    expect(third.stage, Stage.arriving);
    phone
      ..moving = null
      ..hasPin = true
      ..chats = '';
    await t.pump(const Duration(seconds: 2));
    await t.pump();
    expect(third.stage, Stage.arrived);
    third.dispose();
  });
}
