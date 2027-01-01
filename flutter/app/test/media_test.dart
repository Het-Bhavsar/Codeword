import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/chat.dart';
import 'package:meshchat/code.dart';
import 'package:meshchat/media.dart';
import 'package:meshchat/phone.dart';
import 'package:meshchat/store.dart';
import 'package:qr/qr.dart';

import 'app_test.dart' show end, launch;
import 'portrait.dart';

/// What a camera would see of a code, [blur]red and noisy, as brightness.
({Int8List grey, int side}) photoOf(String text, {double px = 5.3, int noise = 30}) {
  final q = QrImage(QrCode(payload: QrPayload.fromString(text), errorCorrectLevel: QrErrorCorrectLevel.low));
  final side = (q.moduleCount * px + 80).ceil();
  final r = Random(4);
  final out = Int8List(side * side);
  for (var y = 0; y < side; y++) {
    for (var x = 0; x < side; x++) {
      final i = ((x - 40) / px).floor(), j = ((y - 40) / px).floor();
      final dark = i >= 0 && j >= 0 && i < q.moduleCount && j < q.moduleCount && q.isDark(j, i);
      out[y * side + x] = ((dark ? 60 : 190) + r.nextInt(noise) - noise ~/ 2).toSigned(8);
    }
  }
  return (grey: out, side: side);
}

void tapLink(WidgetTester tester, String link) {
  for (final t in tester.widgetList<RichText>(find.byType(RichText))) {
    t.text.visitChildren((s) {
      if (s is TextSpan && s.text == link && s.recognizer is TapGestureRecognizer) {
        (s.recognizer! as TapGestureRecognizer).onTap!();
        return false;
      }
      return true;
    });
  }
}

void main() {
  final r = Random(1);
  const letters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
  final code = 'mesh1:${[for (var i = 0; i < 2347; i++) letters[r.nextInt(64)]].join()}';

  test('a whole code comes back from noisy pictures in any order', () {
    final parts = cutCode(code)..shuffle(r);
    final c = CodeCatcher();
    String? got;
    for (final p in parts) {
      final read = readCode(photoOf(p));
      expect(read, p);
      got = c.add(read!);
    }
    expect(got, code);
  });

  test('pieces of two codes and junk do not mix', () {
    final a = cutCode(code), b = cutCode(code.split('').reversed.join());
    final c = CodeCatcher();
    for (final x in [...a.skip(1), 'https://example.com', 'MC1/x/9/3/AA', ...b.take(2), a.first]) {
      expect(c.add(x), null);
    }
    expect(c.have, 1);
    expect(readCode((grey: Int8List(640 * 640), side: 640)), null);
    expect(findCode('Add me. Copy this:\n\n$code\nthanks'), code);
    // As long as the engine makes them.
    final real = code.substring(0, 232);
    expect(findCode('Add me: $real thanks'), real);
    expect(CodeCatcher().add(cutCode(real).single), real);
  });

  test('a camera picture is cut to its middle', () {
    // Two bytes of padding at the end of each row.
    final grey = Uint8List.fromList([1, 2, 3, 4, 0, 0, 5, 6, 7, 8, 0, 0]);
    expect(middle(grey, 4, 2, 6, 1).grey, [2, 3, 6, 7]);
    final bgra = Uint8List.fromList([
      for (var i = 0; i < 8; i++) ...[0, i, 0, 0],
    ]);
    expect(middle(bgra, 2, 4, 8, 4).grey, [2, 3, 4, 5]);
  });

  test('voice notes carry their length and shape in the name', () {
    final v = voiceOf(Attachment('', voiceName(const Duration(seconds: 75), [for (var i = 0; i < 300; i++) i / 300]), 'audio/mp4', 1, 1))!;
    expect((v.length.inSeconds, v.bars.length, v.bars.first < .1, v.bars.last > .9), (75, 36, true, true));
    expect(voiceOf(Attachment('', 'song.m4a', 'audio/mp4', 1, 1)), null);
    expect(voiceName(Duration.zero, []).length, 'voice-1-'.length + 36 + 4);
  });

  test('links are found without the words around them', () {
    List<String> all(String s) => [for (final l in linksIn(s)) s.substring(l.start, l.end)];
    expect(all('See https://a.org/x?y=1. Or (www.b.co.uk/z), ok? me@c.com 3.14 e.g. that'), ['https://a.org/x?y=1', 'www.b.co.uk/z']);
  });

  test('names from others are safe as file names', () {
    expect(safeName('../../etc/passwd'), isNot(contains('/')));
    expect(safeName('..'), '_');
    expect(safeName('a\u202Egpj.apk'), 'a_gpj.apk');
  });

  Future<void> openBen(WidgetTester tester) async {
    await tester.tap(find.text('Ben Roy'));
    await tester.pumpAndSettle();
  }

  testWidgets('two people side by side scan each other and are both checked', (tester) async {
    final (p, s) = await launch(tester);
    Future<void> together() async {
      await tester.tap(find.byTooltip('Add someone'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('You’re together'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Scan their code'));
      await tester.pumpAndSettle();
    }

    Future<void> see(String code) async {
      for (final c in cutCode(code)) {
        p.camera!(c);
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    await together();
    await see('nonsense');
    expect(find.textContaining('That code did not work'), findsOneWidget);
    await see('INVITE');
    expect(find.text('Zoya is added. Now they scan you'), findsOneWidget);
    expect(find.byType(MovingCode), findsOneWidget);
    expect(s.isChecked(9), true);
    await tester.tap(find.text('It worked on theirs'));
    await tester.pumpAndSettle();
    expect(find.byType(ChatPage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await together();
    await see('ANSWER');
    expect(find.byType(ChatPage), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('a voice note is recorded, sent and played', (tester) async {
    final (p, s) = await launch(tester);
    await openBen(tester);
    await tester.tap(find.byTooltip('Voice note'));
    await tester.pumpAndSettle();
    p.mic.level.add(.8);
    await tester.pump();
    await tester.tap(find.byTooltip('Pause'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Go on'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Send voice note'));
    await tester.pumpAndSettle();
    expect(p.mic.did, ['pause', 'resume', 'finish']);
    final sent = p.sent('send_file').single;
    expect((sent['mime'], (sent['name'] as String).startsWith('voice-1-')), ('audio/mp4', true));
    await tester.tap(find.byTooltip('Play'));
    await tester.pumpAndSettle();
    expect(p.sounds.single.did, ['start']);
    await tester.tap(find.byTooltip('Pause'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Play'));
    await tester.pumpAndSettle();
    p.sounds.single.end.add(null);
    await tester.pumpAndSettle();
    expect(p.sounds.single.did, ['start', 'pause', 'resume', 'dispose']);
    // Thrown away, and refused.
    await tester.tap(find.byTooltip('Voice note'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect((p.mic.did.last, p.sent('send_file').length), ('cancel', 1));
    p.hasMic = false;
    await tester.tap(find.byTooltip('Voice note'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No access to the microphone'), findsOneWidget);
    await end(tester, s);
  });

  testWidgets('files and photos are sent, listed and handed on', (tester) async {
    final (p, s) = await launch(tester);
    final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');
    await openBen(tester);
    Future<void> attach(String what) async {
      await tester.tap(find.byTooltip('Attach'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(what));
      await tester.pumpAndSettle();
    }

    p
      ..toPick = (data: Uint8List(5), name: 'plan.pdf', mime: 'application/pdf')
      ..photos = [png, png];
    await attach('File');
    await tester.tap(find.text('plan.pdf'));
    await tester.pumpAndSettle();
    expect(p.shared, [('plan.pdf', 5)]);
    // A file with a warning asks first.
    p.event(p.message(1, 'f', '', file: {'id': 'x', 'name': 'bill.pdf.apk', 'mime': 'application/pdf', 'size': 9}));
    await tester.pumpAndSettle();
    p.files[77] = Uint8List(9);
    p.event({
      'type': 'file', 'contact': 1, 'file': 'x', 'stored': 77, //
      'warnings': [
        {'level': 'Danger', 'reason': 'Program', 'about': 'bill.pdf.apk'},
      ],
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('bill.pdf.apk'));
    await tester.pumpAndSettle();
    expect((p.shared.length, find.text('Open it anyway?').evaluate().length), (1, 1));
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await attach('Photos');
    await attach('Camera');
    expect([for (final c in p.sent('send_file')) c['name']], ['plan.pdf', 'photo.png', 'photo.png', 'photo.png']);
    // Everything shared, and one photo from there.
    await tester.tap(find.text('Over the internet'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Photos, voice, files and links'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Files'));
    await tester.pumpAndSettle();
    expect(find.text('plan.pdf'), findsOneWidget);
    await tester.tap(find.text('Photos'));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel(RegExp('^Photo, You')).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Love it'));
    await tester.pumpAndSettle();
    expect(p.sent('react').single['emoji'], '❤️');
    await tester.tap(find.byTooltip('Save or share'));
    await tester.pumpAndSettle();
    expect(p.shared.last.$1, 'photo.png');
    await tester.tap(find.byTooltip('Delete for me'));
    await tester.pumpAndSettle();
    expect(s.chatWith(contact: 1).messages.where((m) => m.file?.isImage ?? false).length, 2);
    await end(tester, s);
  });

  testWidgets('a link shows its owner first, and a bad one is stopped', (tester) async {
    final (p, s) = await launch(tester);
    await openBen(tester);
    p
      ..event(p.message(1, 'a', 'look at www.example.org please'))
      ..event(p.message(1, 'b', 'pay at http://paypa1.com.evil.net now'));
    await tester.pumpAndSettle();
    tapLink(tester, 'www.example.org');
    await tester.pumpAndSettle();
    expect(p.opened, isEmpty);
    await tester.tap(find.text('Open link'));
    await tester.pumpAndSettle();
    expect(p.opened.single.toString(), 'https://www.example.org');
    tapLink(tester, 'http://paypa1.com.evil.net');
    await tester.pumpAndSettle();
    expect(find.text('This link looks dangerous'), findsOneWidget);
    await tester.tap(find.text('Don’t open it'));
    await tester.pumpAndSettle();
    expect(p.opened.length, 1);
    await end(tester, s);
  });

  testWidgets('the first relay is set once, and stays off when taken out', (tester) async {
    final (p, s) = await launch(tester, (p) => p.relay = null);
    expect(p.sent('set_relay').length, 1);
    await settle(tester, s.setRelay(null));
    await settle(tester, s.save());
    await end(tester, s);
    final again = ChatStore();
    p.commands.clear();
    await settle(tester, again.begin());
    expect(p.sent('set_relay'), isEmpty);
    again.dispose();
  });
}
