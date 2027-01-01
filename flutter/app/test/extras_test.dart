import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/languages.dart';
import 'package:meshchat/media.dart';

import 'app_test.dart' show end, launch, type;
import 'fake.dart';

Future<void> tapOn(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> openExtras(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Settings'));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(find.text('Extras'), 200, scrollable: find.byType(Scrollable).last);
  await tapOn(tester, find.text('Extras'));
}

Future<void> back(WidgetTester tester) async {
  await tester.pageBack();
  await tester.pumpAndSettle();
}

void voice(FakePhone p, String id, int stored) {
  p.files[stored] = Uint8List(4);
  p.event(
    p.message(
      1,
      id,
      '',
      file: {
        'id': 'f$id',
        'name': voiceName(const Duration(seconds: 4), [.5, 1]),
        'mime': 'audio/mp4',
        'size': 4,
      },
    ),
  );
  p.event({'type': 'file', 'contact': 1, 'file': 'f$id', 'stored': stored});
}

List<Map<String, dynamic>> toTool(FakePhone p) => [
  for (final c in p.sent('send'))
    if (c['contact'] == 2) jsonDecode(c['text'] as String) as Map<String, dynamic>,
];

void main() {
  test('every language has its file, and every file its sum', () {
    for (final (_, _, _, file) in languages) {
      expect(packs[file]!.$2, matches(RegExp(r'^[0-9a-f]{64}$')));
    }
    expect({for (final l in languages) l.$3}.length, languages.length);
    expect(packs.containsKey(speechFinder), true);
  });

  testWidgets('voice notes are written out only once a language is on', (tester) async {
    final (p, s) = await launch(tester);
    voice(p, 'a', 71);
    await tester.pumpAndSettle();
    await tapOn(tester, find.text('Ben Roy'));
    expect(find.text('Write it out'), findsNothing);
    await back(tester);

    p.hasWeb = false;
    await openExtras(tester);
    await tapOn(tester, find.text('Voice notes as text'));
    await tester.scrollUntilVisible(find.text('Gujarati'), 300, scrollable: find.byType(Scrollable).last);
    await tapOn(tester, find.text('Gujarati'));
    expect((find.textContaining('did not arrive').evaluate().length, s.language), (1, null));
    p.hasWeb = true;
    await tapOn(tester, find.text('Voice notes as text'));
    await tester.scrollUntilVisible(find.text('Gujarati'), 300, scrollable: find.byType(Scrollable).last);
    await tapOn(tester, find.text('Gujarati'));
    expect([s.language, ...p.fetched], ['gu', 'silero_vad.onnx', 'gu-bn-pa-si-or-as.tzf']);
    await back(tester);
    await back(tester);

    await tapOn(tester, find.text('Ben Roy'));
    p.said = Completer();
    await tester.tap(find.text('Write it out'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Writing it out…'), findsOneWidget);
    // Messages keep arriving meanwhile.
    p.event(p.message(1, 'b', 'are you there'));
    await tester.pumpAndSettle();
    expect(find.textContaining('are you there', findRichText: true), findsWidgets);
    p.said!.complete('meet me at six');
    await tester.pumpAndSettle();
    expect(find.text('meet me at six'), findsOneWidget);
    expect((p.wrote.single['lang'], p.wrote.single['model']), ('gu', '/voice/gu-bn-pa-si-or-as.tzf'));
    expect(p.chats, contains('meet me at six'));

    // Another one is not written out by itself, until that is on.
    voice(p, 'c', 72);
    await tester.pumpAndSettle();
    expect(p.wrote.length, 1);
    await s.setWritingAll(true);
    p.said = Completer()..complete('BAD');
    voice(p, 'd', 73);
    await tester.pumpAndSettle();
    expect((p.wrote.length, find.text('Write it out').evaluate().length), (2, 2));

    await s.setLanguage(null, (_) {});
    await tester.pumpAndSettle();
    expect((p.words.isEmpty, find.text('Write it out').evaluate().length, find.text('meet me at six').evaluate().length), (true, 0, 1));
    await end(tester, s);
  });

  testWidgets('a lock while a note is written out loses no chats', (tester) async {
    final (p, s) = await launch(tester);
    voice(p, 'a', 71);
    await tester.pumpAndSettle();
    await s.setLanguage('en', (_) {});
    p.said = Completer();
    final done = s.writeOut(s.chats.expand((c) => c.messages).single);
    await tester.pumpAndSettle();
    final before = p.chats;
    await s.lock();
    p.said!.complete('too late');
    await done;
    await tester.pumpAndSettle();
    expect((p.chats, s.writing.isEmpty), (before, true));
    await end(tester, s);
  });

  testWidgets('the AI tool gets only shared chats, and people are told', (tester) async {
    final (p, s) = await launch(tester);
    await type2(tester, 'before');
    await openExtras(tester);
    await tapOn(tester, find.text('Connect your own AI tool'));
    await tapOn(tester, find.text('Tara'));
    await tapOn(tester, find.text('It’s my tool'));
    expect((s.tool, find.byType(SwitchListTile).evaluate().length), (2, 1));
    p.event(p.message(1, 'a', 'not shared yet'));
    await tester.pumpAndSettle();
    expect(p.sent('send').where((c) => c['contact'] == 2), isEmpty);

    await tapOn(tester, find.text('Ben Roy'));
    expect(find.textContaining('tells Ben Roy'), findsOneWidget);
    await tapOn(tester, find.text('Cancel'));
    expect(s.chats.any((c) => c.isShared), false);
    await tapOn(tester, find.text('Ben Roy'));
    await tapOn(tester, find.text('Share and tell them'));
    expect([p.sent('send').last['contact'], p.sent('send').last['text']], [1, contains('my own AI tool')]);

    final c = s.chats.firstWhere((c) => c.contact == 1);
    p.event(p.message(1, 'b', 'dinner at "eight"?'));
    await tester.pumpAndSettle();
    await s.send(c, 'yes');
    expect(
      [for (final m in toTool(p)) (m['chat'], m['from'], m['text'])],
      [('Ben Roy', 'Ben Roy', 'dinner at "eight"?'), ('Ben Roy', 'the owner', 'yes')],
    );
    // Too long for one message, in letters of three bytes.
    await s.send(c, 'न' * 900);
    expect(utf8.encode(p.sent('send').last['text'] as String).length, lessThan(2500));
    expect(toTool(p).last['text'], endsWith('…'));
    // Receipts of copies are nobody's message, and must not pile up.
    p.event({'type': 'delivered', 'contact': 2, 'msg': 'copy', 'via': 'relay'});
    // Disappearing ones stay out, and so does what other chats say.
    final n = toTool(p).length;
    p.event(p.message(1, 'v', 'gone soon', vanish: 60));
    await tester.pumpAndSettle();
    await s.setVanish(c, const Duration(minutes: 1));
    await s.send(c, 'gone too');
    expect(toTool(p).length, n);
    await s.setVanish(c, null);

    // Kept after a restart of the app, and hiding ends it.
    expect(p.chats, contains('"shared":true'));
    await s.setHidden(c, true);
    expect([c.isShared, p.sent('send').last['text']], [false, contains('stopped sharing')]);
    p.event(p.message(1, 'h', 'secret'));
    await tester.pumpAndSettle();
    expect(toTool(p).length, n);
    await end(tester, s);
  });

  testWidgets('removing the tool ends all sharing', (tester) async {
    final (p, s) = await launch(tester);
    await s.setTool(2);
    final c = s.chats.firstWhere((c) => c.contact == 1);
    await s.setShared(c, true);
    p.contacts.removeWhere((c) => c['id'] == 2);
    p.event({'id': 0, 'type': 'people'});
    await tester.pumpAndSettle();
    await s.refresh();
    expect((s.tool, c.isShared), (null, false));
    await end(tester, s);
  });

  testWidgets('Tor is offered on Android alone', (tester) async {
    final (p, s) = await launch(tester);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Internet relay'), 200, scrollable: find.byType(Scrollable).last);
    await tester.pumpAndSettle();
    final tor = find.text('Send through Tor', skipOffstage: false);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      expect(tor, findsNothing);
    } else {
      await tapOn(tester, tor);
      await tapOn(tester, find.text('Turn on'));
      expect((p.tor, s.status!.isTorOn), (true, true));
    }
    await end(tester, s);
  }, variant: const TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));
}

/// Writes to Ben and goes back.
Future<void> type2(WidgetTester tester, String text) async {
  await tapOn(tester, find.text('Ben Roy'));
  await type(tester, text);
  await back(tester);
}
