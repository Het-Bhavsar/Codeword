// One person's way through the whole app: the real screens, the real engine
// and real servers. Only Bluetooth, the camera and the clock are pretend.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/chat.dart';
import 'package:meshchat/code.dart';
import 'package:meshchat/main.dart';
import 'package:meshchat/store.dart';

import 'app_test.dart' show end, pin, type;
import 'real.dart';

void main() {
  testWidgets('from sign-up to a new phone', (tester) async {
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final HttpOverrides? old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = old);
    final servers = (await tester.runAsync(() => Future.wait([server('mesh-relay'), server('codeword-directory')])))!;
    addTearDown(() => [for (final (p, _) in servers) p.kill()]);
    final w = World(servers[0].$2, servers[1].$2);
    addTearDown(w.close);

    final (asha, ben, cara, dev) = (w.phone(''), w.phone('Ben Roy'), w.phone('Cara Lim'), w.phone('Dev Shah'));
    asha.stop();
    asha.disk.clear();
    for (final p in [ben, cara, dev]) {
      p.cmd('set_relay', {'url': w.relay});
      p.cmd('name_server', {'url': w.names});
      p.online = false;
    }
    var phone = RealPhone(tester, asha);

    void passed(String what) => debugPrint('PASSED  $what');
    Future<void> until(String what, bool Function() ok) => w.until(tester, what, ok);
    Finder text(String s) => find.textContaining(s, findRichText: true);
    bool sees(String s) => text(s).evaluate().isNotEmpty;
    Future<void> tap(String s) async {
      await tester.ensureVisible(find.text(s).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(s).last);
      await tester.pumpAndSettle();
    }

    Future<void> tip(String s) async {
      await tester.tap(find.byTooltip(s));
      await tester.pumpAndSettle();
    }

    Future<void> back() async {
      await tester.pageBack();
      await tester.pumpAndSettle();
    }

    Future<List<String>> keepKey() async {
      await tap('Show my 24 words');
      final shown = [
        for (final t in tester.widgetList<Text>(find.byType(Text)))
          if (RegExp(r'^[a-z]+$').hasMatch(t.data ?? '')) t.data!,
      ];
      expect(shown.length, 24);
      await tap('I wrote them down');
      for (var i = 0; i < 3; i++) {
        final n = int.parse(RegExp(r'\d+').stringMatch(tester.widget<Text>(find.textContaining('Which word is')).data!)!);
        await tap(shown[n - 1]);
      }
      await tap('Save a copy');
      await tap('Done');
      return shown;
    }

    Future<ChatStore> launch() async {
      final s = ChatStore();
      await tester.pumpWidget(MeshApp(s, key: UniqueKey()));
      s.begin();
      await tester.pumpAndSettle();
      return s;
    }

    // ---- Sign-up ----
    var s = await launch();
    await tester.enterText(find.byType(TextField), 'Asha');
    await tap('Start');
    await tap('Not now');
    await pin(tester, '482913');
    await pin(tester, '482913');
    final words = await keepKey();
    expect(find.text('No chats yet'), findsOneWidget);
    expect(asha.cmd('status')['has_pin'], true);
    passed('sign-up: name, PIN and recovery key');

    // ---- Adding people ----
    asha.online = false;
    await tip('Add someone');
    await tap('They’re far away');
    await tap('Copy my code');
    final answer = ben.cmd('accept', {'card': findCode(phone.clipboard)})['card'] as String;
    phone.clipboard = 'Here you go: $answer';
    await tester.scrollUntilVisible(find.byTooltip('Paste'), 200, scrollable: find.byType(Scrollable).first);
    await tip('Paste');
    expect(find.byType(ChatPage), findsOneWidget);
    await back();
    passed('adding someone far away, with codes');

    Future<void> moment() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    await tip('Add someone');
    await tester.tap(find.text('You’re together'));
    await moment();
    await tester.tap(find.text('Scan their code'));
    await moment();
    for (final piece in cutCode(cara.cmd('invite')['card'] as String)) {
      phone.camera!(piece);
      await tester.pump();
    }
    await moment();
    expect(find.textContaining('Cara Lim is added'), findsOneWidget);
    cara.cmd('finish', {'card': tester.widget<MovingCode>(find.byType(MovingCode)).code});
    await tester.tap(find.text('It worked on theirs'));
    await tester.pumpAndSettle();
    expect(s.isChecked(s.contacts.values.firstWhere((c) => c.name == 'Cara Lim').id), true);
    await back();
    passed('adding someone next to you, with the camera');

    // ---- Nearby, without internet ----
    w
      ..meet(asha, ben)
      ..meet(ben, cara);
    await until('Ben in range', () => sees('Near you'));
    await tap('Ben Roy');
    await type(tester, 'no signal here');
    await until('text over Bluetooth', () => ben.texts.contains('no signal here'));
    await until('receipt', () => tester.widget<Ticks>(find.byType(Ticks).first).state == MsgState.delivered);
    final toAsha = (ben.cmd('contacts') as List).single['id'] as int;
    ben.cmd('send', {'contact': toAsha, 'text': 'same here'});
    await until('answer over Bluetooth', () => sees('same here'));
    await tester.longPress(text('same here').last);
    await tester.pumpAndSettle();
    await tap('👍');
    await until('reaction', () => ben.events.any((e) => '$e'.contains('👍')));
    await back();
    passed('nearby: text, receipt, answer and reaction over Bluetooth');
    await tap('Cara Lim');
    await type(tester, 'through Ben');
    await until('text through Ben’s phone', () => cara.texts.contains('through Ben'));
    await back();
    expect(ben.texts, isNot(contains('through Ben')));
    passed('nearby: a phone in between passes a text on and cannot read it');

    // ---- A group ----
    await tip('New group');
    await tester.enterText(find.byType(TextField), 'Weekend');
    await tester.pump();
    for (final n in ['Ben Roy', 'Cara Lim']) {
      await tester.tap(find.widgetWithText(CheckboxListTile, n));
      await tester.pumpAndSettle();
    }
    await tap('Make group');
    await type(tester, 'who brings tea?');
    await until('group text', () => [ben, cara].every((p) => p.texts.contains('who brings tea?')));
    final g = cara.events.lastWhere((e) => e['text'] == 'who brings tea?')['group'] as String;
    await until('Cara knows the group', () => (cara.cmd('groups') as List).isNotEmpty);
    cara.cmd('send', {'group': g, 'text': 'I do'});
    await until('group answer', () => sees('I do'));
    await back();
    passed('group: made, sent to both, answered');

    // ---- Over the internet ----
    w.part();
    for (final p in [asha, ben, cara]) {
      p.online = true;
    }
    w.ahead += 120;
    await until('out of range', () => !sees('Near you'));
    await tap('Ben Roy');
    await type(tester, 'home now');
    await until('text over the internet', () => ben.texts.contains('home now'));
    ben.cmd('send', {'contact': toAsha, 'text': 'me too'});
    await until('answer over the internet', () => sees('me too'));
    passed('internet: text both ways through the server');
    final plan = Uint8List.fromList([for (var i = 0; i < 200000; i++) (i * i) >> 7 & 255]);
    phone.toPick = (data: plan, name: 'plan.pdf', mime: 'application/pdf');
    await tip('Attach');
    await tap('File');
    await until('file', () => ben.events.any((e) => e['type'] == 'file'));
    expect(ben.openFile(ben.events.lastWhere((e) => e['type'] == 'file')['stored'] as int), plan);
    final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');
    ben.sendFile(jsonEncode({'cmd': 'send_file', 'contact': toAsha, 'name': 'sea.png', 'mime': 'image/png', 'caption': 'the sea'}), png);
    await until('photo', () => sees('the sea') && asha.events.any((e) => e['type'] == 'file'));
    await back();
    passed('media: a file out and a photo in, whole, through the server');

    // ---- Usernames ----
    dev.online = true;
    final name = 'devshah.4821';
    dev.cmd('name_reserve', {'name': name});
    await until('reserved', () => dev.events.any((e) => e['what'] == 'reserved'));
    await tip('Add someone');
    await tap('By username');
    await tester.enterText(find.byType(TextField), name);
    await tester.ensureVisible(find.text('Find'));
    await tester.tap(find.text('Find'));
    await until('found', () => find.text('Ask to chat').evaluate().isNotEmpty);
    await tester.ensureVisible(find.text('Ask to chat'));
    await tester.tap(find.text('Ask to chat'));
    await until('asked', () => sees('Request sent'));
    await tap('OK');
    w.ahead += 120;
    await until('request there', () => (dev.cmd('names')['asked'] as List).isNotEmpty);
    dev.cmd('name_accept', {'id': (dev.cmd('names')['asked'] as List).first['id']});
    w.ahead += 120;
    await until('yes came back', () => sees('Dev Shah'));
    passed('username: found, asked, accepted');

    // ---- Pinning ----
    List<String> order() => [for (final c in s.chats) s.titleOf(c)];
    final last = order().last;
    await tester.longPress(find.text(last).last);
    await tester.pumpAndSettle();
    await tap('Pin $last to the top');
    expect(order().first, last);
    passed('a pinned chat goes to the top');

    // ---- Lock, and a restart ----
    await s.lock();
    await tester.pumpAndSettle();
    ben.cmd('send', {'contact': toAsha, 'text': 'are you asleep?'});
    await until('sign of a message while locked', () => asha.events.any((e) => e['type'] == 'locked_message'));
    expect(sees('are you asleep?'), false);
    await end(tester, s);
    asha.stop();
    s = await launch();
    expect(find.text('Enter your PIN'), findsOneWidget);
    await pin(tester, '111222');
    expect(find.text('Wrong PIN'), findsOneWidget);
    await pin(tester, '482913');
    expect(order().first, last);
    await tap('Ben Roy');
    expect(sees('are you asleep?') && sees('home now') && sees('the sea'), true);
    await back();
    passed('log-in: locked phone still receives, wrong PIN refused, chats and pin survive a restart');

    // ---- A call for help, seen on the lock screen or not ----
    w.meet(asha, cara);
    cara.cmd('help_call', {'reason': 0, 'name': 'Cara', 'place': 'the bridge'});
    await until('call for help', () => sees('the bridge'));
    cara.cmd('help_over');
    await until('end of the call', () => !sees('the bridge'));
    w.part();
    passed('a call for help nearby appears and ends');

    // ---- To a new phone, with everything ----
    Future<void> show(String code) async {
      for (final piece in cutCode(code)) {
        phone.camera!(piece);
        await tester.pump();
      }
      await moment();
    }

    final next = w.phone('');
    final movedAt = w.seen.length;
    await tip('Settings');
    await tester.scrollUntilVisible(find.text('Move to a new phone'), 300, scrollable: find.byType(Scrollable).first);
    await tap('Move to a new phone');
    await tap('Start');
    for (final d in '482913'.split('')) {
      await tester.tap(find.text(d));
      await tester.pump();
    }
    await moment();
    await show(next.cmd('move_in')['card'] as String);
    expect(find.text('Now scan this with the new phone'), findsOneWidget);
    next.cmd('move_scan', {'card': tester.widget<MovingCode>(find.byType(MovingCode)).code});
    ben.cmd('send', {'contact': toAsha, 'text': 'sent in the middle'});
    await until('the old phone is empty', () => s.stage == Stage.welcome);
    expect(sees('Everything is on your new phone now'), true);
    expect(asha.disk, isEmpty);
    expect(w.seen.length - movedAt, greaterThan(plan.length), reason: 'the file went along');
    await end(tester, s);
    passed('move: the old phone hands everything over and erases itself');

    next.stop();
    phone = RealPhone(tester, next);
    s = await launch();
    await pin(tester, '482913');
    expect(order().first, last);
    await until('what came in the middle', () => s.chats.any((c) => c.messages.any((m) => m.text == 'sent in the middle')));
    final file0 = s.chats.expand((c) => c.messages).firstWhere((m) => m.file?.name == 'plan.pdf');
    expect(next.openFile(file0.file!.stored!), plan);
    await tap('Ben Roy');
    expect(sees('home now') && sees('the sea') && sees('are you asleep?'), true);
    await type(tester, 'from the new phone');
    await until('text from the new phone', () => ben.texts.contains('from the new phone'));
    await back();
    passed('move: chats, files, pins and the PIN are on the new phone, and nobody had to add it');

    // And on, with the screens on the new side this time.
    await end(tester, s);
    next.screens = null;
    final me = w.phone('');
    me.stop();
    me.disk.clear();
    phone = RealPhone(tester, me);
    s = await launch();
    await tester.ensureVisible(find.text('Move from my old phone'));
    await tester.tap(find.text('Move from my old phone'));
    await moment();
    final card = next.cmd('move_out', {'pin': '482913', 'card': tester.widget<MovingCode>(find.byType(MovingCode)).code})['card'] as String;
    await tester.tap(find.text('Scan my old phone'));
    await moment();
    await show(card);
    expect(find.text('Your chats are coming'), findsOneWidget);
    String? step() => (next.cmd('status')['moving'] as Map<String, dynamic>?)?['step'] as String?;
    for (var i = 0; i < 100 && step() != 'ready'; i++) {
      await w.step(tester, i);
    }
    final files = {for (final k in next.disk.keys.where((k) => k.startsWith('file_'))) int.parse(k.substring(5)): k};
    next.cmd('move_begin', {'bytes': 1000});
    for (final n in files.keys) {
      next.sendFile(jsonEncode({'cmd': 'move_file', 'number': n}), next.openFile(n)!);
    }
    next.cmd('move_finish');
    await until('everything is here', () => s.stage == Stage.arrived);
    await until('the old phone is empty too', () => next.disk.isEmpty);
    await tap('Open my chats');
    expect(order().first, last);
    await tap('Ben Roy');
    expect(sees('from the new phone'), true);
    await back();
    passed('move: the new phone takes everything over, with the screens on that side');

    // ---- Everything lost, and back on a new phone ----
    final file = me.backup!;
    await tip('Settings');
    await tester.scrollUntilVisible(find.text('Delete everything'), 300, scrollable: find.byType(Scrollable).first);
    await tap('Delete everything');
    await tap('Delete');
    expect(me.disk, isEmpty);
    await end(tester, s);
    me.backup = file;
    s = await launch();
    await tap(tester.widget<Text>(find.textContaining('Your old account was found')).data!);
    await tester.enterText(find.byType(TextField).last, words.join(' '));
    await tester.pump();
    await tap('Bring it back');
    await tap('Not now');
    await pin(tester, '593027');
    await pin(tester, '593027');
    await keepKey();
    expect(sees('Ben Roy') && sees('Cara Lim'), true);
    w.ahead += 120;
    await until('Ben heard of the new phone', () => ben.events.any((e) => e['type'] == 'restored'));
    ben.cmd('send', {'contact': toAsha, 'text': 'welcome back'});
    await until('a text after the recovery', () => sees('welcome back'));
    passed('recovery: people are back, and can write again');

    // ---- Nothing readable on the way ----
    final seen = latin1.decode(w.seen.takeBytes());
    for (final t in [
      'no signal here',
      'same here',
      'through Ben',
      'who brings tea',
      'home now',
      'plan.pdf',
      'the sea',
      'Weekend',
      'Ben Roy',
    ]) {
      expect(seen.contains(t), false, reason: '$t could be read on the way');
    }
    passed('nothing readable over Bluetooth or at the servers');
    await end(tester, s);
  }, timeout: const Timeout(Duration(minutes: 5)));
}
