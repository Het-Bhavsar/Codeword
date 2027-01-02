import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/look.dart';
import 'package:meshchat/server.dart';
import 'package:meshchat/store.dart';

import 'app_test.dart' show end, launch;
import 'portrait.dart' show settle;

final key = '0a1b' * 8;
final url = 'https://chat.example.com/$key';
final code = 'codeword-server:$url';

Future<void> tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> openServer(WidgetTester tester) async {
  await tap(tester, find.byTooltip('Settings'));
  await tester.scrollUntilVisible(find.text('Server'), 200, scrollable: find.byType(Scrollable).last);
  await tap(tester, find.text('Server'));
}

void main() {
  setUp(() => ChatStore.nameServer = 'https://names.example');
  tearDown(() => ChatStore.nameServer = '');

  test('a join code is found in a message, and nothing else is taken for one', () {
    expect(serverIn('Here:\n$code\nsee you'), url);
    expect(serverIn('codeword-server:https://pc.tail1.ts.net:8443/$key.'), 'https://pc.tail1.ts.net:8443/$key');
    for (final bad in [
      url,
      'codeword-server:http://chat.example.com/$key',
      'codeword-server:https://chat.example.com/',
      'codeword-server:https://chat.example.com/${key}0',
      'codeword-server:https://a@chat.example.com/$key',
      'mesh1:abc',
    ]) {
      expect(serverIn(bad), null, reason: bad);
    }
    expect(hostOf(url), 'chat.example.com');
  });

  testWidgets('a private server from settings, and back again', (tester) async {
    final (p, s) = await launch(tester);
    expect(p.nameServer, 'https://names.example');
    await openServer(tester);
    await tap(tester, find.text('Use a private server'));

    p.clipboard = 'hello';
    await tap(tester, find.byTooltip('Paste'));
    expect(find.textContaining('not a join code'), findsOneWidget);
    p.clipboard = 'Join mine! $code';
    await tap(tester, find.byTooltip('Paste'));
    expect(find.textContaining('chat.example.com does not answer'), findsOneWidget);
    expect(p.relay, homeRelay, reason: 'nothing changes before it answers');

    p.servers.add(url);
    await tap(tester, find.text('Continue'));
    expect(find.textContaining('only people who use that server too'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect(p.relay, homeRelay);
    await tap(tester, find.text('Use a private server'));
    await tap(tester, find.byTooltip('Paste'));
    await tap(tester, find.text('Use it'));
    expect((p.relay, p.nameServer, s.isPrivate), (url, '$url/names', true));
    expect(find.text('chat.example.com'), findsOneWidget);
    expect(find.textContaining(key), findsNothing, reason: 'the key is a secret');

    await tap(tester, find.text('Let someone else join it'));
    p.clipboard = '';
    await tap(tester, find.text('Copy it'));
    expect(p.clipboard, code);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tap(tester, find.text('Use only Bluetooth'));
    await tap(tester, find.text('Only Bluetooth').last);
    expect((p.relay, p.nameServer), (null, null));
    await tap(tester, find.text('Use Codeword’s server'));
    await tap(tester, find.text('Use it'));
    expect((p.relay, p.nameServer, s.isPrivate), (homeRelay, 'https://names.example', false));
    await tap(tester, find.text('Run your own'));
    expect(p.opened, [serverGuide]);
    await end(tester, s);
  });

  testWidgets('chosen on the first screen, Codeword’s own server never hears of this phone', (tester) async {
    final (p, s) = await launch(
      tester,
      (p) => p
        ..isSetUp = false
        ..relay = null
        ..contacts = []
        ..servers.add(url),
    );
    await tap(tester, find.text('Use a private server'));
    await tap(tester, find.text('Scan the join code'));
    p.camera!('https://example.com');
    await tester.pumpAndSettle();
    expect(find.text('That is another kind of code.'), findsOneWidget);
    p.camera!(code);
    await tester.pumpAndSettle();
    expect(find.textContaining('Using chat.example.com'), findsOneWidget);
    await tester.ensureVisible(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'Asha');
    await tap(tester, find.text('Start'));
    expect([for (final c in p.sent('set_relay')) c['url']], [url]);
    expect([for (final c in p.sent('name_server')) c['url']], ['$url/names']);
    await end(tester, s);
  });

  testWidgets('the code of a server is not taken for a person', (tester) async {
    final (p, s) = await launch(tester);
    await tap(tester, find.byTooltip('Add someone'));
    await tap(tester, find.text('They’re far away'));
    p.clipboard = code;
    await tester.scrollUntilVisible(find.byTooltip('Paste'), 200, scrollable: find.byType(Scrollable).first);
    await tap(tester, find.byTooltip('Paste'));
    expect(find.textContaining('code of a server'), findsOneWidget);
    await settle(tester, s.save());
    await end(tester, s);
  });
}
