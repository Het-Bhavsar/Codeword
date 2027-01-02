// The whole app on someone's own server: real screens, real engine, and the
// program from server/ that people run at home.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/code.dart';
import 'package:meshchat/look.dart';
import 'package:meshchat/main.dart';
import 'package:meshchat/server.dart';
import 'package:meshchat/store.dart';

import 'app_test.dart' show end, pin, type;
import 'real.dart';
import 'server_test.dart' show openServer;

void main() {
  testWidgets('a private server carries everything, and Codeword’s own hears nothing', (tester) async {
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final HttpOverrides? old = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = old);
    final data = Directory.systemTemp.createTempSync('codeword-private');
    addTearDown(() => data.deleteSync(recursive: true));
    final (own, code, real) = (await tester.runAsync(() => privateServer(data)))!;
    addTearDown(own.kill);
    final public = (await tester.runAsync(() => Future.wait([server('mesh-relay'), server('codeword-directory')])))!;
    addTearDown(() => [for (final (p, _) in public) p.kill()]);
    final w = World(public[0].$2, public[1].$2)..also['https://private.test'] = real;
    addTearDown(w.close);
    final url = serverIn(code)!;

    final (asha, ben, dev) = (w.phone(''), w.phone('Ben Roy'), w.phone('Dev Shah'));
    asha.stop();
    asha.disk.clear();
    for (final p in [ben, dev]) {
      p.cmd('set_relay', {'url': url});
      p.cmd('name_server', {'url': '$url/names'});
    }
    final phone = RealPhone(tester, asha)..servers.add(url);
    Future<void> tap(String s) async {
      await tester.ensureVisible(find.text(s).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(s).last);
      await tester.pumpAndSettle();
    }

    final s = ChatStore();
    await tester.pumpWidget(MeshApp(s));
    s.begin();
    await tester.pumpAndSettle();
    await tap('Use a private server');
    phone.clipboard = code;
    await tester.tap(find.byTooltip('Paste'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'Asha');
    await tap('Start');
    await tap('Not now');
    await pin(tester, '482913');
    await pin(tester, '482913');
    await tap('Later');

    await tester.tap(find.byTooltip('Add someone'));
    await tester.pumpAndSettle();
    await tap('They’re far away');
    await tap('Copy my code');
    phone.clipboard = ben.cmd('accept', {'card': findCode(phone.clipboard)})['card'] as String;
    await tester.scrollUntilVisible(find.byTooltip('Paste'), 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.byTooltip('Paste'));
    await tester.pumpAndSettle();
    await type(tester, 'on our own server');
    await w.until(tester, 'text', () => ben.texts.contains('on our own server'));
    final toAsha = (ben.cmd('contacts') as List).single['id'] as int;
    ben.cmd('send', {'contact': toAsha, 'text': 'nobody else here'});
    await w.until(tester, 'answer', () => find.textContaining('nobody else here', findRichText: true).evaluate().isNotEmpty);
    final plan = Uint8List.fromList([for (var i = 0; i < 200000; i++) (i * i) >> 7 & 255]);
    phone.toPick = (data: plan, name: 'plan.pdf', mime: 'application/pdf');
    await tester.tap(find.byTooltip('Attach'));
    await tester.pumpAndSettle();
    await tap('File');
    await w.until(tester, 'file', () => ben.events.any((e) => e['type'] == 'file'));
    expect(ben.openFile(ben.events.lastWhere((e) => e['type'] == 'file')['stored'] as int), plan);
    await tester.pageBack();
    await tester.pumpAndSettle();

    dev.cmd('name_reserve', {'name': 'devshah.4821'});
    await w.until(tester, 'username', () => dev.events.any((e) => e['what'] == 'reserved'));
    expect(w.asked, isNotEmpty);
    expect(w.asked.where((a) => !a.startsWith('$url/')), isEmpty, reason: 'nothing went anywhere else');

    // Away from it, and everyone with it.
    await openServer(tester);
    await tap('Use Codeword’s server');
    await tap('Use it');
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    final before = w.asked.length;
    await w.until(tester, 'the other server', () => w.asked.skip(before).any((a) => a.startsWith(homeRelay)));
    ben.cmd('set_relay', {'url': homeRelay});
    await tap('Ben Roy');
    await type(tester, 'moved over');
    await w.until(tester, 'text after the change', () => ben.texts.contains('moved over'));
    await end(tester, s);
  });
}
