// Draws the screens with made-up chats: `flutter test test/shots.dart --update-goldens`
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/chat.dart';
import 'package:meshchat/devices.dart';
import 'package:meshchat/extras.dart';
import 'package:meshchat/help.dart';
import 'package:meshchat/home.dart';
import 'package:meshchat/look.dart';
import 'package:meshchat/main.dart';
import 'package:meshchat/media.dart';
import 'package:meshchat/store.dart';

import 'devices_test.dart' show show;
import 'fake.dart';
import 'fit.dart';
import 'portrait.dart';

Future<void> fonts() async {
  final root = Platform.environment['FLUTTER_ROOT'] ?? '/opt/flutter';
  Future<void> load(String family, List<String> files) async {
    final l = FontLoader(family);
    for (final f in files) {
      l.addFont(Future.value(ByteData.sublistView(File(f).readAsBytesSync())));
    }
    await l.load();
  }

  final dir = '$root/bin/cache/artifacts/material_fonts';
  for (final family in ['Roboto', 'CupertinoSystemText', 'CupertinoSystemDisplay', '.SF UI Text', '.SF UI Display']) {
    await load(family, [
      for (final w in ['Regular', 'Medium', 'Bold']) '$dir/Roboto-$w.ttf',
    ]);
  }
  await load('MaterialIcons', ['$dir/MaterialIcons-Regular.otf']);
  await load('Gabarito', ['assets/Gabarito.ttf']);
  shotFallback = ['Roboto', 'Emoji'];
  await load('Emoji', ['/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf']);
}

/// A made-up picture: hills at dusk.
Future<Uint8List> picture() async {
  final r = ui.PictureRecorder();
  final c = Canvas(r);
  const size = Rect.fromLTWH(0, 0, 720, 540);
  c.drawRect(size, Paint()..shader = ui.Gradient.linear(Offset.zero, const Offset(0, 400), const [Color(0xFF274B7A), Color(0xFFF2A65A)]));
  c.drawCircle(const Offset(500, 300), 52, Paint()..color = const Color(0xFFFFE9B8));
  for (final (i, color) in const [Color(0xFF53607A), Color(0xFF34445C), Color(0xFF1B2A3A)].indexed) {
    final y = 330.0 + i * 60;
    c.drawPath(
      Path()
        ..moveTo(0, y + 40)
        ..cubicTo(150, y - 90 + i * 40, 260, y + 70, 400, y)
        ..cubicTo(520, y - 60, 620, y + 40, 720, y - 30 + i * 20)
        ..lineTo(720, 540)
        ..lineTo(0, 540)
        ..close(),
      Paint()..color = color,
    );
  }
  final image = await r.endRecording().toImage(720, 540);
  return (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

/// The screens for media, hiding, help, devices and extras.
Future<void> _more(
  WidgetTester tester,
  FakePhone p,
  ChatStore store,
  Future<void> Function(String) shot,
  DateTime Function(int, int, [int]) at,
) async {
  Future<void> tap(Finder f) async {
    if (fit == null) await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tapSeen(tester, f);
    await tester.pumpAndSettle();
  }

  Future<void> back() async {
    await tester.pageBack();
    await tester.pumpAndSettle();
  }

  final ben = store.chatWith(contact: 1);
  final bars = [for (var i = 0; i < 36; i++) .25 + .7 * math.sin(i * .9).abs() * math.sin(i * .23 + .4).abs()];
  ben.messages.addAll([
    Msg('v1', from: 1, text: '', at: at(0, 5), file: Attachment('v', voiceName(const Duration(seconds: 9), bars), 'audio/mp4', 9, 51))
      ..words = 'Bring a warm jacket, it gets cold at the top after sunset',
    Msg(
      'v2',
      from: null,
      text: '',
      at: at(0, 6),
      file: Attachment('w', voiceName(const Duration(seconds: 4), bars.reversed.toList()), 'audio/mp4', 9, 52),
    )..read = true,
    Msg('f1', from: 1, text: '', at: at(0, 6), file: Attachment('p', 'Trail map.pdf', 'application/pdf', 1840000, 53)),
  ]);
  await store.setLanguage('en', (_) {});
  await tap(find.text('Ben Roy').last);
  await shot('voice');
  await tap(find.byTooltip('Attach'));
  await shot('attach');
  await tester.tapAt(const Offset(200, 90));
  await tester.pumpAndSettle();
  await tap(find.byTooltip('Voice note'));
  for (final b in [...bars, ...bars]) {
    p.mic.level.add(b);
  }
  await tester.pumpAndSettle();
  await shot('recording');
  await tap(find.byTooltip('Delete'));
  final context = tester.element(find.byType(ChatPage));
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SharedPage(store, ben))).ignore();
  await tester.pumpAndSettle();
  await settle(tester);
  await shot('media');
  await tap(find.bySemanticsLabel(RegExp('^Photo, ')).first);
  await settle(tester);
  await shot('photo');
  await back();
  await back();
  await back();

  await tap(find.text('Tara Shah').last);
  for (final t in tester.widgetList<RichText>(find.byType(RichText))) {
    t.text.visitChildren((s) {
      if (s is TextSpan && s.recognizer is TapGestureRecognizer) (s.recognizer! as TapGestureRecognizer).onTap!();
      return true;
    });
  }
  await tester.pumpAndSettle();
  await shot('link');
  await tap(find.text('Don’t open it'));
  await back();

  await store.setHidden(store.chatWith(contact: 4), true);
  store.showHidden(true);
  final home = Navigator.of(tester.element(find.byType(HomePage)));
  home.push(MaterialPageRoute<void>(builder: (_) => HiddenPage(store))).ignore();
  await tester.pumpAndSettle();
  await shot('hidden');
  await back();
  store.showHidden(false);
  await store.setHidden(store.chatWith(contact: 4), false);

  p.devices = [
    {'id': 77, 'name': 'Tablet', 'ready': true, 'main': false},
    {'id': 78, 'name': 'Work phone', 'ready': true, 'main': false},
  ];
  store.devices = await store.mesh.devices();
  home.push(MaterialPageRoute<void>(builder: (_) => DevicesPage(store))).ignore();
  await tester.pumpAndSettle();
  await shot('devices');
  await back();
  p.devices = [];
  store.devices = [];

  home.push(MaterialPageRoute<void>(builder: (_) => ExtrasPage(store))).ignore();
  await tester.pumpAndSettle();
  await shot('extras');
  await store.setTool(3);
  await store.setShared(store.chats.firstWhere((c) => c.isGroup), true);
  home.push(MaterialPageRoute<void>(builder: (_) => ToolPage(store))).ignore();
  await tester.pumpAndSettle();
  await shot('tool');
  await back();
  await back();
  await store.setTool(null);

  openHelp(tester.element(find.byType(HomePage)), store).ignore();
  await tester.pumpAndSettle();
  await shot('sos');
  await back();
  p.helps.add(p.help(name: 'Imran', place: 'Blue gate, second floor', reason: 1));
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpAndSettle();
  await shot('sos-in');
  p.helps.clear();
  await tester.pump(const Duration(seconds: 4));
  await tester.pumpAndSettle();
}

/// Both sides of a move to another phone.
Future<void> _moveOut(WidgetTester tester, FakePhone p, ChatStore store, Future<void> Function(String) shot) async {
  Future<void> wait() async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  final before = p.pin;
  p.pin = '482913';
  await tapSeen(tester, find.text('Move to a new phone'));
  await wait();
  await shot('move-ask');
  await tapSeen(tester, find.text('Start'));
  await wait();
  for (final d in '482913'.split('')) {
    await tapSeen(tester, find.text(d));
    await tester.pump();
  }
  await wait();
  await show(tester, p, 'move1:${'N' * 43}');
  await wait();
  await shot('move-answer');
  p.move('old', 'ready');
  await wait();
  p.move('old', 'moving', done: 31 << 20, total: 48 << 20);
  await wait();
  await shot('move-out');
  p.move('old', 'last');
  await wait();
  await shot('move-last');
  p.move('old', 'moving', done: 31 << 20, total: 48 << 20);
  await wait();
  await tapSeen(tester, find.text('Cancel'));
  await wait();
  p.pin = before;
}

Future<void> _moveIn(WidgetTester tester, FakePhone p, ChatStore store, Future<void> Function(String) shot) async {
  Future<void> wait() async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
  }

  await tapSeen(tester, find.text('Move from my old phone'));
  await wait();
  await shot('move-code');
  p.online = true;
  await store.scanOld('move2:${'O' * 130}');
  p.move('new', 'moving', done: 31 << 20, total: 48 << 20);
  await wait();
  await shot('move-in');
  p
    ..isSetUp = true
    ..move('new', 'last');
  await wait();
  p
    ..moving = null
    ..chats = ''
    ..hasPin = true;
  await wait();
  await shot('move-here');
  await store.wipe();
  await wait();
}

/// Settings, Server, and back.
Future<void> _servers(WidgetTester tester, FakePhone p, ChatStore store, Future<void> Function(String) shot) async {
  Future<void> tap(Finder f) async {
    await tapSeen(tester, f);
    await tester.pumpAndSettle();
  }

  Future<void> back() async {
    await tester.pageBack();
    await tester.pumpAndSettle();
  }

  await tester.scrollUntilVisible(find.text('Server'), 200, scrollable: find.byType(Scrollable).last);
  await tester.ensureVisible(find.text('Server'));
  await tester.pumpAndSettle();
  await tap(find.text('Server'));
  await shot('server');
  await tap(find.text('Use a private server'));
  p.clipboard = 'codeword-server:https://chat.example.com/${'0a' * 16}';
  await tap(find.byTooltip('Paste'));
  await shot('server-join');
  await back();
  await store.setRelay('https://chat.example.com/${'0a' * 16}');
  await tester.pumpAndSettle();
  await shot('server-own');
  await tap(find.text('Let someone else join it'));
  await shot('server-code');
  await back();
  await store.setRelay(homeRelay);
  await back();
  await tester.scrollUntilVisible(find.text('Hills, tea and bad puns'), -300, scrollable: find.byType(Scrollable).last);
  await tester.pumpAndSettle();
}

void main() {
  for (final look in ['light', 'dark']) {
    testWidgets(look, (tester) async {
      debugDisableShadows = false;
      await tester.runAsync(fonts);
      tester.view
        ..physicalSize = const Size(1170, 2532)
        ..devicePixelRatio = 3
        ..padding = const FakeViewPadding(top: 141, bottom: 102);
      fitTo(tester);
      final p = FakePhone(tester)
        ..contacts = [
          {'id': 1, 'name': 'Ben Roy', 'safety': '48213 90177 26504 81936 55120 73849 10265 94471 38092 67715 20958 43361'},
          {'id': 2, 'name': 'Tara Shah', 'safety': '1' * 60},
          {'id': 3, 'name': 'Imran', 'safety': '1' * 60},
          {'id': 4, 'name': 'Lucia Costa', 'safety': '1' * 60},
        ]
        ..groups = [
          {
            'id': 'g',
            'name': 'Sunday trek',
            'admin': true,
            'members': [1, 2, 3],
            'strangers': 0,
          },
        ]
        ..nearby = [1, 2, 3]
        ..hasPin = true;
      p.files[50] = (await tester.runAsync(picture))!;
      ChatStore.nameServer = 'https://names.example';
      addTearDown(() => ChatStore.nameServer = '');
      final store = ChatStore();
      await tester.pumpWidget(MeshApp(store));
      await store.begin();
      await store.setLook(look);
      final today = DateTime.now();
      DateTime at(int h, int m, [int back = 0]) => DateTime(today.year, today.month, today.day - back, h, m);
      void add(String key, Msg m, {MsgState? state}) {
        final c = store.chats.firstWhere((c) => c.key == key);
        if (state == MsgState.read) m.read = true;
        if (state == MsgState.delivered) m.delivered = {1, 2, 3, 4};
        c.messages.add(m);
      }

      const me = null;
      add('c1', Msg('1', from: 1, text: 'Did you get home?', at: at(21, 40, 1)));
      add(
        'c1',
        Msg('2', from: me, text: 'Yes, just now. No signal on the whole road', at: at(21, 52, 1)),
        state: MsgState.read,
      );
      add('c1', Msg('3', from: 1, text: 'Look at this', at: at(0, 1)));
      add(
        'c1',
        Msg('4', from: 1, text: 'From the top, this morning', at: at(0, 1), file: Attachment('f', 'a.png', 'image/png', 9, 50))
          ..reactions = {0: '❤️'},
      );
      add(
        'c1',
        Msg('5', from: me, text: 'Beautiful! Are we still on for Sunday?', at: at(0, 2)),
        state: MsgState.read,
      );
      add('c1', Msg('6', from: 1, text: 'Yes. Meet at 5:30 at the old gate', at: at(0, 3), replyTo: '5')..reactions = {0: '👍'});
      add(
        'c1',
        Msg('7', from: me, text: 'Perfect, I will bring tea', at: at(0, 3)),
        state: MsgState.delivered,
      );
      add('c1', Msg('8', from: me, text: 'There is no internet up there, so stay in Bluetooth range', at: at(0, 4)));
      final g = store.chats.firstWhere((c) => c.isGroup)
        ..messages.add(Msg('1', from: 3, text: 'Bus leaves at 5 sharp', at: at(0, 1)))
        ..messages.add(Msg('2', from: 1, text: 'I have the snacks 🍪', at: at(0, 2)))
        ..messages.add(Msg('3', from: 2, text: 'Who has the big water bottle?', at: at(0, 2)))
        ..unread = 3;
      expect(g.unread, 3);
      add(
        'c2',
        Msg('1', from: 2, text: 'Your parcel is held: http://paypa1.com/pay', at: at(18, 20, 1))
          ..warnings = ['Danger: LookalikeLetters (paypa1.com)'],
      );
      add(
        'c3',
        Msg('1', from: me, text: 'Sent you the address', at: at(11, 5, 2)),
        state: MsgState.read,
      );
      add('c4', Msg('1', from: 4, text: 'See you next week 👋', at: at(9, 15, 4)));
      final faces = (await tester.runAsync(() async => [for (var i = 0; i < 4; i++) (await cutFace(await portrait(i)))!]))!;
      await settle(tester, store.setProfile('Hills, tea and bad puns', faces[0]));
      for (final (id, who, bio) in [(1, 1, 'Climbing on Sundays. Call me after 7'), (2, 2, 'Design student'), (4, 3, '')]) {
        final face = faces[who];
        final of = (face.length / 2200).ceil();
        for (var i = 0; i < of; i++) {
          final end = (i + 1) * 2200;
          p.event({
            'type': 'profile', 'contact': id, 'revision': 1, 'part': i, 'of': of, 'bio': bio, //
            'picture': base64Encode(face.sublist(i * 2200, end < face.length ? end : face.length)),
          });
        }
      }
      await settle(tester);
      await store.setChecked(1, true);
      await store.setChecked(4, true);
      await tester.pumpAndSettle();
      Future<void> shot(String name) => expectLater(find.byType(MeshApp), matchesGoldenFile('shots/$look-$name.png'));

      await shot('chats');
      for (final p in const [Offset(60, 90)]) {
        final g = await tester.startGesture(tester.getCenter(find.text('Ben Roy')));
        await g.moveBy(p);
        await tester.pump(const Duration(milliseconds: 16));
        await g.moveBy(p);
        for (var i = 0; i < 12; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await shot('grab');
        await g.up();
        await tester.pumpAndSettle();
      }
      await tapSeen(tester, find.text('Ben Roy'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 230));
      await shot('open');
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => precacheImage(ResizeImage(MemoryImage(p.files[50]!), width: 720), tester.element(find.byType(Scaffold).last)),
      );
      await tester.pumpAndSettle();
      await shot('chat');
      if (fit != null) {
        final meet = find.textContaining('Meet at 5:30', findRichText: true);
        for (var i = 0; i < 20 && meet.evaluate().isEmpty; i++) {
          await tester.drag(find.byType(Scrollable).first, const Offset(0, 60));
          await tester.pumpAndSettle();
        }
      }
      await tester.ensureVisible(find.textContaining('Meet at 5:30', findRichText: true).last);
      await tester.pumpAndSettle();
      await tester.longPress(find.textContaining('Meet at 5:30', findRichText: true).last);
      await tester.pumpAndSettle();
      await shot('menu');
      await tapSeen(tester, find.byIcon(Icons.add).last);
      await tester.pumpAndSettle();
      await shot('more');
      await tester.tapAt(const Offset(200, 60));
      await tester.pumpAndSettle();
      await tapSeen(tester, find.text('In range, over Bluetooth'));
      await tester.pumpAndSettle();
      await shot('info');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tapSeen(tester, find.text('Tara Shah'));
      await tester.pumpAndSettle();
      await shot('warning');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tapSeen(tester, find.byTooltip('Add someone'));
      await tester.pumpAndSettle();
      await shot('ways');
      await tapSeen(tester, find.text('By username'));
      await tester.pumpAndSettle();
      if (fit != null) await tester.pumpAndSettle(const Duration(milliseconds: 300));
      await typeSeen(tester, find.byType(TextField), 'noor.5127');
      await tapSeen(tester, find.text('Find'));
      await tester.pump();
      p.nameNews('found', 'noor.5127');
      await tester.pumpAndSettle();
      await typeSeen(tester, find.byType(TextField), 'Asha from the trek');
      await tester.pumpAndSettle();
      await shot('found');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tapSeen(tester, find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tapSeen(tester, find.text('Username'));
      await tester.pumpAndSettle();
      await typeSeen(tester, find.byType(TextField), 'asha.2741');
      await tester.pumpAndSettle();
      await shot('username');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      p.asked = [
        {'id': 'aa', 'name': 'Noor', 'text': 'We sat together on the bus. I took the photo of the lake', 'at': 0},
        {'id': 'bc', 'name': 'Dev', 'text': '', 'at': 0},
      ];
      p.nameNews('asked');
      await tester.pumpAndSettle();
      await tapSeen(tester, find.textContaining('want to chat'));
      await tester.pumpAndSettle();
      await shot('asked');
      p.asked = [];
      p.nameNews('asked');
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tapSeen(tester, find.byTooltip('Add someone'));
      await tester.pumpAndSettle();
      await tapSeen(tester, find.text('You’re together'));
      await tester.pumpAndSettle();
      await shot('together');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tapSeen(tester, find.byTooltip('Add someone'));
      await tester.pumpAndSettle();
      await tapSeen(tester, find.text('They’re far away'));
      await tester.pumpAndSettle();
      await shot('add');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tapSeen(tester, find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await shot('settings');
      await _servers(tester, p, store, shot);
      await _moveOut(tester, p, store, shot);
      await tester.pumpAndSettle();
      if (find.byTooltip('Settings').evaluate().isNotEmpty) await tapSeen(tester, find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await tapSeen(tester, find.text('Hills, tea and bad puns'));
      await tester.pumpAndSettle();
      await shot('profile');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tapSeen(tester, find.text('Sunday trek'));
      await tester.pumpAndSettle();
      await shot('group');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tapSeen(tester, find.byTooltip('New group'));
      await tester.pumpAndSettle();
      await tapSeen(tester, find.text('Ben Roy').last);
      await tapSeen(tester, find.text('Lucia Costa').last);
      await typeSeen(tester, find.byType(TextField), 'Beach day');
      await tester.pumpAndSettle();
      await shot('newgroup');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await _more(tester, p, store, shot, at);
      p.online = false;
      p.nearby = [1];
      store.status = await store.mesh.status();
      await store.refresh();
      await tester.pumpAndSettle();
      await shot('offline');
      p
        ..biometrics = ['Face ID']
        ..facePin = '482913'
        ..refusesFace = true;
      await store.lock();
      store.biometrics = await store.mesh.biometrics();
      await tester.pumpAndSettle();
      await shot('lock');
      await store.wipe();
      await tester.pumpAndSettle();
      await tester.runAsync(() => precacheImage(const AssetImage('assets/icon.png'), tester.element(find.byType(Scaffold).last)));
      await tester.pumpAndSettle();
      await shot('welcome');
      await _moveIn(tester, p, store, shot);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('I have a recovery key'));
      await tester.pumpAndSettle();
      await tapSeen(tester, find.text('I have a recovery key'));
      await tester.pumpAndSettle();
      await shot('recover');
      await tester.pageBack();
      await tester.pumpAndSettle();
      await typeSeen(tester, find.byType(TextField), 'Asha');
      await tester.ensureVisible(find.text('Start'));
      await tester.pumpAndSettle();
      await tapSeen(tester, find.text('Start'));
      await tester.pumpAndSettle();
      await shot('picture');
      await tapSeen(tester, find.text('Not now'));
      await tester.pumpAndSettle();
      for (final d in const ['4', '8', '2']) {
        await tapSeen(tester, find.text(d));
        await tester.pumpAndSettle();
      }
      await shot('pin');
      for (final d in const ['9', '1', '3', '4', '8', '2', '9', '1', '3']) {
        await tapSeen(tester, find.text(d));
        await tester.pumpAndSettle(const Duration(milliseconds: 300));
      }
      await shot('face');
      await tapSeen(tester, find.text('Only my PIN'));
      await tester.pumpAndSettle();
      await shot('key');
      await tapSeen(tester, find.text('Show my 24 words'));
      await tester.pumpAndSettle();
      await shot('words');
      await tapSeen(tester, find.text('I wrote them down'));
      await tester.pumpAndSettle();
      await shot('check');
      store.finishSetup();
      await tester.pumpAndSettle();
      await shot('empty');
      await tester.pumpWidget(const SizedBox());
      store.dispose();
      tester.view.reset();
      debugDisableShadows = true;
    }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
  }

  // Frames of the first screen's picture, 30 a second into `test/shots/story`.
  testWidgets(
    'story',
    (tester) async {
      await tester.runAsync(fonts);
      tester.view
        ..physicalSize = const Size(780, 1688)
        ..devicePixelRatio = 2
        ..padding = const FakeViewPadding(top: 94, bottom: 68);
      FakePhone(tester).isSetUp = false;
      final store = ChatStore();
      await tester.pumpWidget(MeshApp(store));
      await store.begin();
      for (var n = 0; n < 350; n++) {
        await tester.pump(const Duration(microseconds: 33333));
        await expectLater(find.byType(MeshApp), matchesGoldenFile('shots/story/${'$n'.padLeft(4, '0')}.png'));
      }
      await tester.pumpWidget(const SizedBox());
      store.dispose();
      tester.view.reset();
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    skip: !const bool.fromEnvironment('clip'),
  );

  // Frames of the motion, for a video: 30 a second into `test/shots/clip`.
  testWidgets(
    'clip',
    (tester) async {
      debugDisableShadows = false;
      await tester.runAsync(fonts);
      tester.view
        ..physicalSize = const Size(780, 1688)
        ..devicePixelRatio = 2
        ..padding = const FakeViewPadding(top: 94, bottom: 68);
      final p = FakePhone(tester)
        ..isSetUp = false
        ..biometrics = ['Face ID'];
      final store = ChatStore();
      await tester.pumpWidget(MeshApp(store));
      await store.begin();
      var n = 0;
      Future<void> roll(int frames) async {
        for (var i = 0; i < frames; i++) {
          await tester.pump(const Duration(microseconds: 33333));
          await expectLater(find.byType(MeshApp), matchesGoldenFile('shots/clip/${'${n++}'.padLeft(4, '0')}.png'));
        }
      }

      await roll(26);
      await typeSeen(tester, find.byType(TextField), 'Asha');
      await roll(8);
      await tester.tap(find.text('Start'));
      await roll(24);
      await tester.tap(find.text('Not now'));
      await roll(24);
      for (final d in '482913482913'.split('')) {
        await tester.tap(find.text(d));
        await roll(d == '3' ? 16 : 4);
      }
      await roll(26);
      await tester.tap(find.text('Turn on Face ID'));
      await roll(30);
      await tester.tap(find.text('Show my 24 words'));
      await roll(56);
      store.finishSetup();
      p
        ..contacts = [
          {'id': 1, 'name': 'Ben Roy', 'safety': '1' * 60},
          {'id': 2, 'name': 'Tara Shah', 'safety': '2' * 60},
          {'id': 3, 'name': 'Imran', 'safety': '3' * 60},
          {'id': 4, 'name': 'Lucia Costa', 'safety': '4' * 60},
        ]
        ..nearby = [1, 2, 3];
      store.status = await store.mesh.status();
      await store.refresh();
      await store.setLook('light');
      await store.setChecked(1, true);
      p.event(p.message(4, 'l', 'See you next week'));
      p.event(p.message(1, 'a', 'I got the tickets! Saturday, front row')..['via'] = 'bluetooth');
      await roll(34);
      await tester.tap(find.text('Ben Roy'));
      await roll(30);
      await tester.longPress(find.textContaining('tickets', findRichText: true).last);
      await roll(34);
      await tester.tap(find.byIcon(Icons.add).last);
      await roll(34);
      await tester.tap(find.text('🎉'));
      await roll(40);
      await tester.pumpWidget(const SizedBox());
      store.dispose();
      tester.view.reset();
      debugDisableShadows = true;
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
    skip: !const bool.fromEnvironment('clip'),
  );
}
