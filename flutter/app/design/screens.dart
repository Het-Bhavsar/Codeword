// Screens that are designed but not built. Nothing here is in the app: it is
// drawn by `test/board.dart` with the app's own parts, so that a screen can
// move into `lib/` once its feature works.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:meshchat/look.dart';
import 'package:meshchat/motion.dart';
import 'package:meshchat/people.dart';

/// File name, title, what is missing, and the screen.
final List<(String, String, String, WidgetBuilder)> designed = [
  ('passkey', 'Passkey instead of words', 'Needs a web address we own, and probably Apple’s paid account.', (_) => const _Passkey()),
  ('username', 'Pick a username', 'Needs a server, and legal clearance in India.', (_) => const _Username()),
  ('add-ways', 'Ways to add someone', 'Copying a code works today. Scanning, links and usernames don’t.', (_) => const _Ways()),
  ('scan', 'Scan a code', 'The camera part isn’t built.', (_) => const _Scan()),
  ('found', 'Found by username', 'Needs the username server.', (_) => const _Found()),
  ('attach', 'Attach anything', 'Photos work once a relay runs. The rest isn’t built.', (_) => const _Attach()),
  ('recording', 'Record a voice note', 'Not built. It would need the internet.', (_) => const _Recording()),
  (
    'voice',
    'Voice notes, as sound and text',
    'Not built. The text would be made on the phone, and only if you turn it on.',
    (_) => const _Voice(),
  ),
  ('media', 'Everything shared in a chat', 'Not built.', (_) => const _Media()),
  ('photo', 'Photo, full screen', 'Not built.', (_) => const _PhotoView()),
  ('link', 'Before a risky link opens', 'The warning works in chats. Opening links isn’t built.', (_) => const _Link()),
  ('devices', 'Linked devices', 'Not built. This is the biggest piece left.', (_) => const _Devices()),
  ('approve', 'Approve a new device', 'Not built.', (_) => const _Approve()),
  ('hidden', 'Hidden chats', 'Not built.', (_) => const _Hidden()),
  ('sos', 'Call for help nearby', 'Not built. It reaches only phones with this app.', (_) => const _Sos()),
  ('sos-in', 'Someone nearby needs help', 'Not built.', (_) => const _SosIn()),
  (
    'reach',
    'More ways to reach people',
    'Relay works in tests. Satellite is only simulated. Tor and LoRa aren’t built.',
    (_) => const _Reach(),
  ),
  ('extras', 'Extras, all off', 'Not built.', (_) => const _Extras()),
];

const _green = Color(0xFF35C884), _red = Color(0xFFFF875C), _blue = Color(0xFF5BAEFF), _pink = Color(0xFFFF8DB4);

Widget _big(String s, {double size = 29, TextAlign align = TextAlign.center, Color? color}) => Text(
  s,
  textAlign: align,
  style: TextStyle(fontSize: size, height: 1.14, fontWeight: FontWeight.w800, color: color),
);

Widget _say(BuildContext c, String s, {TextAlign align = TextAlign.center, double size = 17, Color? color}) => Text(
  s,
  textAlign: align,
  style: TextStyle(fontSize: size, height: 1.38, color: color ?? Look.of(c).faint),
);

Widget _icon(IconData i, Color c, [double size = 44, Petal shape = const Petal(6, .1)]) => Morph(
  shape,
  color: c,
  size: size,
  child: Icon(i, color: ink, size: size * .5),
);

Widget _quiet(String s) => Padding(
  padding: const EdgeInsets.symmetric(vertical: 14),
  child: Text(
    s,
    textAlign: TextAlign.center,
    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
  ),
);

/// A page with a picture, words, and its buttons at the bottom.
class _Ask extends StatelessWidget {
  const _Ask({required this.art, required this.title, required this.text, required this.actions, this.extra});
  final Widget art;
  final String title, text;
  final List<Widget> actions;
  final Widget? extra;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(28, 12, 28, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Spacer(),
            Center(child: art),
            const SizedBox(height: 30),
            _big(title),
            const SizedBox(height: 12),
            _say(context, text),
            if (extra != null) ...[const SizedBox(height: 22), extra!],
            const Spacer(),
            ...actions,
          ],
        ),
      ),
    ),
  );
}

class _Passkey extends StatelessWidget {
  const _Passkey();
  @override
  Widget build(BuildContext context) => _Ask(
    art: SizedBox(
      width: 250,
      height: 190,
      child: Stack(
        children: [
          const Positioned(left: 0, top: 10, child: Morph(Petal(8, .07), color: _blue, size: 170)),
          const Positioned(left: 46, top: 56, child: Icon(Icons.face, size: 78, color: ink)),
          Positioned(right: 0, bottom: 0, child: _icon(Icons.key, sun, 104, const Petal(5, .12))),
        ],
      ),
    ),
    title: 'Use a passkey instead?',
    text:
        'No words to write down. Your phone’s password manager keeps the key, and Face ID unlocks it on your next phone. '
        'If you lose that Apple or Google account, the key goes with it.',
    actions: [
      FilledButton(onPressed: () {}, child: const Text('Save a passkey')),
      _quiet('Use 24 words'),
    ],
  );
}

class _Username extends StatelessWidget {
  const _Username();
  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 0, 28, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _big('Let people find you', size: 33, align: TextAlign.left),
              const SizedBox(height: 10),
              _say(context, 'Anyone who knows your exact username can ask to chat. There is no list to browse.', align: TextAlign.left),
              const SizedBox(height: 26),
              Container(
                padding: const EdgeInsets.fromLTRB(22, 16, 14, 16),
                decoration: BoxDecoration(color: l.raised, borderRadius: BorderRadius.circular(30)),
                child: Row(
                  children: [
                    Text(
                      '@',
                      style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700, color: l.faint),
                    ),
                    const Expanded(
                      child: Text('asha.draws', style: TextStyle(fontSize: 30, fontWeight: FontWeight.w700)),
                    ),
                    _icon(Icons.check, _green, 46),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(left: 22),
                child: _say(context, 'It’s free', align: TextAlign.left),
              ),
              const SizedBox(height: 26),
              Section(null, [
                for (final (i, t) in const [
                  (Icons.visibility_outlined, 'The server learns your username and your public key. Not your contacts or chats.'),
                  (Icons.sync_problem, 'If a username ever points to a new key, your friends get a warning.'),
                  (Icons.delete_outline, 'Give it up whenever you like. Nobody else can take it for a year.'),
                ])
                  ListTile(
                    leading: Icon(i),
                    title: Text(t, style: const TextStyle(fontSize: 16, height: 1.3)),
                  ),
              ]),
              const Spacer(),
              FilledButton(onPressed: () {}, child: const Text('Reserve it')),
              _quiet('Stay hidden'),
            ],
          ),
        ),
      ),
    );
  }
}

class _Ways extends StatelessWidget {
  const _Ways();
  @override
  Widget build(BuildContext context) => Theme(
    data: sunTheme(),
    child: Scaffold(
      appBar: AppBar(title: const Text('Add someone')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
          child: Column(
            children: [
              Expanded(
                flex: 5,
                child: Container(
                  width: double.infinity,
                  decoration: BoxDecoration(color: ink, borderRadius: BorderRadius.circular(38)),
                  padding: const EdgeInsets.all(26),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _icon(Icons.qr_code_scanner, sun, 92),
                      const Spacer(),
                      _big('You’re together', size: 31, align: TextAlign.left, color: Colors.white),
                      const SizedBox(height: 6),
                      _say(
                        context,
                        'Scan each other’s phones. They start out checked, so nobody can slip in between.',
                        align: TextAlign.left,
                        color: const Color(0xFFC9D6D0),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                flex: 4,
                child: Row(
                  spacing: 12,
                  children: [
                    for (final (i, c, t, s) in const [
                      (Icons.link, _pink, 'Send a link', 'Works once. Compare numbers later.'),
                      (Icons.alternate_email, _blue, 'Username', 'If they reserved one.'),
                    ])
                      Expanded(
                        child: Container(
                          padding: const EdgeInsets.all(20),
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(34)),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _icon(i, c, 66, const Petal(5, .12)),
                              const Spacer(),
                              _big(t, size: 23, align: TextAlign.left),
                              const SizedBox(height: 4),
                              _say(context, s, align: TextAlign.left, size: 15.5, color: const Color(0xFF4C5B54)),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _Scan extends StatelessWidget {
  const _Scan();
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF0B110E),
    body: SafeArea(
      child: Column(
        children: [
          Row(
            children: [
              IconButton(
                onPressed: () {},
                icon: const Icon(Icons.close, color: Colors.white),
              ),
              const Spacer(),
              IconButton(
                onPressed: () {},
                icon: const Icon(Icons.flashlight_on_outlined, color: Colors.white),
              ),
            ],
          ),
          const Spacer(),
          SizedBox.square(
            dimension: 322,
            child: Stack(
              alignment: Alignment.center,
              children: [
                const Morph(Petal(12, .035), color: sun, size: 322, stroke: 7),
                Transform.rotate(
                  angle: -.06,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: const ColoredBox(color: Colors.white, child: QrCodeView('a made-up code for this picture', size: 130)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 30),
          _big('Point at their code', color: Colors.white),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 40),
            child: _say(context, 'Then they scan yours, and you’re both checked.', color: const Color(0xFFC9D6D0)),
          ),
          const Spacer(),
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 0, 28, 16),
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: sun, foregroundColor: ink),
              onPressed: () {},
              icon: const Icon(Icons.qr_code),
              label: const Text('Show my code'),
            ),
          ),
        ],
      ),
    ),
  );
}

class _Found extends StatelessWidget {
  const _Found();
  @override
  Widget build(BuildContext context) => Tinted(
    hueFor(5),
    child: _Ask(
      art: const Avatar('Noor', seed: 5, size: 176),
      title: 'Noor',
      text: '@noor.k',
      extra: const Notice('Anyone can pick this name. Before you share anything private, compare safety numbers in person or on a call.'),
      actions: [
        FilledButton(onPressed: () {}, child: const Text('Ask to chat')),
        _quiet('Not the right person'),
      ],
    ),
  );
}

AppBar _chatBar(BuildContext context, String name, int seed, String under) => AppBar(
  toolbarHeight: 66,
  titleSpacing: 0,
  leading: const Icon(Icons.arrow_back_ios_new, size: 22),
  title: Row(
    spacing: 11,
    children: [
      Avatar(name, seed: seed, size: 46, isChecked: true),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(name, style: const TextStyle(fontSize: 20, height: 1.2, fontWeight: FontWeight.w700)),
          Text(
            under,
            style: TextStyle(fontSize: 14, height: 1.25, fontWeight: FontWeight.w400, color: Look.of(context).faint),
          ),
        ],
      ),
    ],
  ),
);

Widget _bubble(BuildContext context, {required bool mine, required Color hue, required Widget child}) => Align(
  alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
  child: Container(
    constraints: const BoxConstraints(maxWidth: 312),
    margin: const EdgeInsets.only(top: 9),
    padding: const EdgeInsets.fromLTRB(16, 11, 15, 11),
    decoration: BoxDecoration(
      color: mine ? hue : Look.of(context).raised,
      borderRadius: BorderRadius.only(
        topLeft: const Radius.circular(24),
        topRight: const Radius.circular(24),
        bottomLeft: Radius.circular(mine ? 24 : 8),
        bottomRight: Radius.circular(mine ? 8 : 24),
      ),
    ),
    child: DefaultTextStyle.merge(
      style: TextStyle(fontSize: 17.5, height: 1.3, color: mine ? ink : Look.of(context).text),
      child: child,
    ),
  ),
);

/// Sound as a row of bars, filled up to where it plays.
class _Wave extends StatelessWidget {
  const _Wave(this.color, {this.played = 1, this.bars = 34, this.height = 40});
  final Color color;
  final double played, height;
  final int bars;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        for (var i = 0; i < bars; i++)
          Container(
            width: 3.4,
            height: height * (.16 + .84 * (math.sin(i * .55) * math.sin(i * 1.7 + 1)).abs()),
            decoration: BoxDecoration(
              color: color.withValues(alpha: i / bars < played ? 1 : .32),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
      ],
    ),
  );
}

Widget _composer(BuildContext context, Color hue) => Padding(
  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
  child: Row(
    spacing: 8,
    children: [
      RoundButton(Icons.add, tooltip: 'Attach', size: 52, onTap: () {}),
      const Expanded(
        child: TextField(decoration: InputDecoration(hintText: 'Message')),
      ),
      _icon(Icons.mic, hue, 52),
    ],
  ),
);

class _Voice extends StatelessWidget {
  const _Voice();
  @override
  Widget build(BuildContext context) => Tinted(
    hueFor(1),
    child: Builder(
      builder: (context) {
        final l = Look.of(context), hue = hueFor(1);
        Widget note(Color c, double played, String time, bool mine) => SizedBox(
          width: 262,
          child: Row(
            spacing: 12,
            children: [
              Morph(
                const Petal(6, .1),
                color: mine ? ink : hue,
                size: 46,
                child: Icon(Icons.play_arrow, color: mine ? hue : ink, size: 28),
              ),
              Expanded(child: _Wave(c, played: played, bars: 26, height: 34)),
              Text(time, style: const TextStyle(fontSize: 14)),
            ],
          ),
        );
        return Scaffold(
          appBar: _chatBar(context, 'Ben Roy', 1, 'Over the internet'),
          body: SafeArea(
            child: Column(
              children: [
                Expanded(
                  child: ListView(
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                    children: [
                      _bubble(context, mine: true, hue: hue, child: note(ink, 1, '0:07', true)),
                      _bubble(
                        context,
                        mine: false,
                        hue: hue,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            note(l.text, .55, '0:19', false),
                            Divider(height: 22, color: l.line),
                            const Text('I’m at the north gate. The queue is long, so bring water, and the tickets are on my phone.'),
                            const SizedBox(height: 6),
                            Row(
                              spacing: 5,
                              children: [
                                Icon(Icons.phonelink_lock, size: 15, color: l.faint),
                                Flexible(
                                  child: Text(
                                    'Written out on this phone. May have mistakes.',
                                    style: TextStyle(fontSize: 13.5, color: l.faint),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      _bubble(context, mine: true, hue: hue, child: const Text('Where do I find you?')),
                    ],
                  ),
                ),
                _composer(context, hue),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _Recording extends StatelessWidget {
  const _Recording();
  @override
  Widget build(BuildContext context) => Tinted(
    hueFor(1),
    child: Builder(
      builder: (context) => Scaffold(
        appBar: _chatBar(context, 'Ben Roy', 1, 'Over the internet'),
        body: SafeArea(
          child: Column(
            children: [
              const Spacer(),
              const Stack(
                alignment: Alignment.center,
                children: [
                  Opacity(opacity: .25, child: Morph(Petal(9, .09), color: _blue, size: 300)),
                  Opacity(opacity: .5, child: Morph(Petal(7, .1, .3), color: _blue, size: 232)),
                  Morph(
                    Petal(6, .1),
                    color: _blue,
                    size: 164,
                    child: Icon(Icons.mic, size: 68, color: ink),
                  ),
                ],
              ),
              const SizedBox(height: 26),
              _big('0:12', size: 52),
              const SizedBox(height: 4),
              _say(context, 'Let go to send. Slide up to keep talking.'),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 36),
                child: _Wave(Look.of(context).text, bars: 44, height: 62, played: .8),
              ),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.fromLTRB(36, 0, 36, 20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    RoundButton(Icons.delete_outline, tooltip: 'Delete', size: 62, onTap: () {}),
                    RoundButton(Icons.pause, tooltip: 'Pause', size: 62, onTap: () {}),
                    _icon(Icons.arrow_upward, _blue, 74),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// A made-up photo.
class _Scene extends StatelessWidget {
  const _Scene(this.seed);
  final int seed;
  @override
  Widget build(BuildContext context) => CustomPaint(painter: _ScenePainter(seed), child: const SizedBox.expand());
}

class _ScenePainter extends CustomPainter {
  _ScenePainter(this.seed);
  final int seed;
  @override
  void paint(Canvas canvas, Size s) {
    final r = math.Random(seed * 7 + 3), a = hues[seed % 7], b = hues[(seed * 3 + 2) % 7];
    canvas
      ..clipRect(Offset.zero & s)
      ..drawRect(
        Offset.zero & s,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color.lerp(a, Colors.white, .55)!, Color.lerp(b, Colors.white, .15)!],
          ).createShader(Offset.zero & s),
      )
      ..drawCircle(Offset(s.width * (.2 + r.nextDouble() * .6), s.height * .32), s.shortestSide * .11, Paint()..color = Colors.white);
    for (var k = 0; k < 3; k++) {
      final p = Path()..moveTo(0, s.height);
      final phase = r.nextDouble() * 6;
      for (var x = 0.0; x <= s.width + 8; x += 8) {
        p.lineTo(x, s.height * (.52 + k * .15 + .07 * math.sin(x / s.width * (4 + k) + phase)));
      }
      canvas.drawPath(
        p
          ..lineTo(s.width, s.height)
          ..close(),
        Paint()..color = Color.lerp(b, ink, .25 + k * .24)!,
      );
    }
  }

  @override
  bool shouldRepaint(_ScenePainter o) => o.seed != seed;
}

class _Attach extends StatelessWidget {
  const _Attach();
  @override
  Widget build(BuildContext context) => Tinted(
    hueFor(1),
    child: Builder(
      builder: (context) => Scaffold(
        appBar: _chatBar(context, 'Ben Roy', 1, 'Over the internet'),
        body: Column(
          children: [
            Expanded(
              child: ListView(
                reverse: true,
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
                children: [_bubble(context, mine: false, hue: _blue, child: const Text('Send me the pictures from the hill!'))],
              ),
            ),
            Container(
              decoration: BoxDecoration(
                color: Look.of(context).raised,
                borderRadius: const BorderRadius.vertical(top: Radius.circular(38)),
              ),
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 34),
              child: Column(
                children: [
                  SizedBox(
                    height: 132,
                    child: Row(
                      spacing: 8,
                      children: [
                        for (var i = 1; i < 4; i++)
                          Expanded(
                            child: Stack(
                              children: [
                                ClipRRect(borderRadius: BorderRadius.circular(24), child: _Scene(i)),
                                if (i < 3)
                                  Positioned(
                                    right: 7,
                                    top: 7,
                                    child: Morph(
                                      const Petal(6, .1),
                                      color: _blue,
                                      size: 32,
                                      child: Text(
                                        '$i',
                                        style: const TextStyle(color: ink, fontWeight: FontWeight.w800),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      for (final (i, c, t) in [
                        (Icons.photo_library_outlined, hues[0], 'Photos'),
                        (Icons.photo_camera_outlined, hues[2], 'Camera'),
                        (Icons.insert_drive_file_outlined, hues[3], 'File'),
                        (Icons.person_outline, hues[5], 'Contact'),
                      ])
                        Column(
                          spacing: 7,
                          children: [
                            _icon(i, c, 66),
                            Text(t, style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600)),
                          ],
                        ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  _say(context, 'The place and camera details are removed before sending.', size: 15),
                  const SizedBox(height: 14),
                  FilledButton(
                    style: FilledButton.styleFrom(backgroundColor: _blue, foregroundColor: ink),
                    onPressed: () {},
                    child: const Text('Send 2 photos'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _Media extends StatelessWidget {
  const _Media();
  @override
  Widget build(BuildContext context) => Tinted(
    hueFor(1),
    child: Builder(
      builder: (context) => Scaffold(
        appBar: AppBar(leading: const Icon(Icons.arrow_back_ios_new, size: 22), title: const Text('Shared with Ben')),
        body: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
              child: Row(
                spacing: 8,
                children: [
                  for (final (i, t) in const ['Photos', 'Voice', 'Files', 'Links'].indexed)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 10),
                      decoration: BoxDecoration(color: i == 0 ? _blue : Look.of(context).raised, borderRadius: BorderRadius.circular(22)),
                      child: Text(
                        t,
                        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: i == 0 ? ink : null),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: GridView.count(
                crossAxisCount: 3,
                mainAxisSpacing: 6,
                crossAxisSpacing: 6,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  for (var i = 1; i < 19; i++) ClipRRect(borderRadius: BorderRadius.circular(i % 4 == 1 ? 58 : 22), child: _Scene(i)),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _PhotoView extends StatelessWidget {
  const _PhotoView();
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: const Color(0xFF0B110E),
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              spacing: 12,
              children: [
                Icon(Icons.close, color: Colors.white),
                Avatar('Ben', seed: 1, size: 40, isChecked: true),
                Expanded(
                  child: Text(
                    'Ben Roy, today 12:01',
                    style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Expanded(
              child: ClipRRect(borderRadius: BorderRadius.circular(36), child: const _Scene(9)),
            ),
            const SizedBox(height: 16),
            const Text(
              'From the top, this morning',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white, fontSize: 18),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (final (i, c) in [
                  (Icons.reply, hues[1]),
                  (Icons.favorite_border, hues[0]),
                  (Icons.save_alt, hues[2]),
                  (Icons.delete_outline, hues[4]),
                ])
                  _icon(i, c, 62),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class _Link extends StatelessWidget {
  const _Link();
  @override
  Widget build(BuildContext context) => _Ask(
    art: _icon(Icons.link_off, _red, 168, const Petal(8, .12)),
    title: 'This link looks fake',
    text: 'It is made to look like a bank, but the address belongs to someone else.',
    extra: Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(color: Look.of(context).raised, borderRadius: BorderRadius.circular(26)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text.rich(
            TextSpan(
              style: const TextStyle(fontSize: 18, height: 1.35),
              children: [
                TextSpan(
                  text: 'mybank.com.',
                  style: TextStyle(color: Look.of(context).faint),
                ),
                const TextSpan(
                  text: 'login-check.example',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          _say(
            context,
            'The bold part is who really owns it. This was checked on your phone. Nobody was told.',
            align: TextAlign.left,
            size: 15.5,
          ),
        ],
      ),
    ),
    actions: [
      FilledButton(onPressed: () {}, child: const Text('Don’t open it')),
      _quiet('Open it anyway'),
    ],
  );
}

class _Devices extends StatelessWidget {
  const _Devices();
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(leading: const Icon(Icons.arrow_back_ios_new, size: 22), title: const Text('Your devices')),
    body: ListView(
      children: [
        const SizedBox(height: 10),
        SizedBox(
          height: 218,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned(left: 34, top: 20, child: _icon(Icons.smartphone, _pink, 152)),
              Positioned(right: 38, top: 0, child: _icon(Icons.laptop_mac, _blue, 116, const Petal(5, .12))),
              Positioned(right: 92, bottom: 0, child: _icon(Icons.tablet_mac, _green, 92, const Petal(4, .14, .4))),
            ],
          ),
        ),
        const SizedBox(height: 22),
        Section(null, [
          for (final (i, n, s, here) in const [
            (Icons.smartphone, 'This iPhone', 'Since 3 January', true),
            (Icons.laptop_mac, 'MacBook', 'Used 20 minutes ago', false),
            (Icons.tablet_mac, 'iPad', 'Used yesterday', false),
          ])
            ListTile(
              leading: Icon(i),
              title: Text(n),
              subtitle: Text(s),
              trailing: here ? null : Text('Remove', style: TextStyle(fontSize: 16, color: Look.of(context).warn)),
            ),
        ], note: 'Each one has its own keys. Your friends see when you add or remove one.'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: FilledButton.icon(onPressed: () {}, icon: const Icon(Icons.add), label: const Text('Add a device')),
        ),
      ],
    ),
  );
}

class _Approve extends StatelessWidget {
  const _Approve();
  @override
  Widget build(BuildContext context) => _Ask(
    art: _icon(Icons.laptop_mac, _blue, 176, const Petal(5, .12)),
    title: 'Let this MacBook in?',
    text: 'It will get your new messages. Check that it shows these same three words.',
    extra: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 8,
      children: [
        for (final (w, c) in const [('tiger', _pink), ('ocean', _blue), ('velvet', _green)])
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 19, vertical: 12),
            decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(26)),
            child: Text(
              w,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: ink),
            ),
          ),
      ],
    ),
    actions: [
      FilledButton.icon(onPressed: () {}, icon: const Icon(Icons.face), label: const Text('They match, let it in')),
      _quiet('This isn’t me'),
    ],
  );
}

class _Hidden extends StatelessWidget {
  const _Hidden();
  @override
  Widget build(BuildContext context) => Theme(
    data: themeFor(Brightness.dark),
    child: Builder(
      builder: (context) => Scaffold(
        appBar: AppBar(leading: const Icon(Icons.close), title: const Text('Hidden chats')),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          children: [
            _say(context, 'Pull the chat list down and hold to get here. No sign of it shows anywhere else.', align: TextAlign.left),
            const SizedBox(height: 20),
            for (final (n, id, s, t) in const [
              ('Lucia Costa', 4, 'Don’t tell anyone yet', '12:40'),
              ('Dr. Mehta', 6, 'The results are in', 'Yesterday'),
              ('Surprise party', 3, 'Cake is ordered 🎂', 'Monday'),
            ])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Row(
                  spacing: 14,
                  children: [
                    Avatar(n, seed: id, size: 60, isChecked: id != 3, isGroup: id == 3),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(n, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                          _say(context, s, align: TextAlign.left, size: 16),
                        ],
                      ),
                    ),
                    _say(context, t, size: 14.5),
                  ],
                ),
              ),
            const SizedBox(height: 22),
            Section(null, [
              SwitchListTile(
                title: const Text('Show notifications'),
                subtitle: const Text('They only say “New message”'),
                value: false,
                onChanged: (_) {},
              ),
              const ListTile(
                title: Text('Open with'),
                trailing: Text('Its own PIN', style: TextStyle(fontSize: 16)),
              ),
            ], note: 'Someone who takes the phone apart could still tell that hidden chats exist.'),
          ],
        ),
      ),
    ),
  );
}

class _Sos extends StatelessWidget {
  const _Sos();
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: _red,
    body: SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Align(
              alignment: Alignment.centerLeft,
              child: Icon(Icons.close, color: ink, size: 28),
            ),
            const SizedBox(height: 16),
            _big('Call for help nearby', size: 40, align: TextAlign.left, color: ink),
            const SizedBox(height: 10),
            _say(
              context,
              'Every phone with $appName in Bluetooth range gets this and passes it on. No internet needed. Call your emergency number first if you can.',
              align: TextAlign.left,
              color: ink,
            ),
            const SizedBox(height: 22),
            Wrap(
              spacing: 9,
              runSpacing: 9,
              children: [
                for (final (i, t) in const ['I’m hurt', 'Fire', 'Trapped', 'Need water', 'Someone is missing'].indexed)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 19, vertical: 12),
                    decoration: BoxDecoration(color: i == 2 ? ink : const Color(0x33FFFFFF), borderRadius: BorderRadius.circular(25)),
                    child: Text(
                      t,
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: i == 2 ? Colors.white : ink),
                    ),
                  ),
              ],
            ),
            const Spacer(),
            const Center(
              child: Morph(
                Petal(8, .1),
                color: ink,
                size: 226,
                child: Text(
                  'Hold for\n3 seconds',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white, fontSize: 29, height: 1.1, fontWeight: FontWeight.w800),
                ),
              ),
            ),
            const Spacer(),
            _say(context, 'This one isn’t private. Anyone nearby can read it, and it shows your name.', color: ink),
          ],
        ),
      ),
    ),
  );
}

class _SosIn extends StatelessWidget {
  const _SosIn();
  @override
  Widget build(BuildContext context) => _Ask(
    art: _icon(Icons.campaign, _red, 184, const Petal(8, .1)),
    title: 'Someone nearby is trapped',
    text: 'Sent 2 minutes ago by “Imran”, over Bluetooth. Other phones may have passed it on, so they could be some way off.',
    extra: const Notice(
      'You have never met this person in the app, so it could be a false call. Stay safe, and call your emergency number.',
    ),
    actions: [
      FilledButton(
        style: FilledButton.styleFrom(backgroundColor: _red, foregroundColor: ink),
        onPressed: () {},
        child: const Text('I can help'),
      ),
      _quiet('Hide this'),
    ],
  );
}

class _Reach extends StatelessWidget {
  const _Reach();
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(leading: const Icon(Icons.arrow_back_ios_new, size: 22), title: const Text('How messages travel')),
    body: ListView(
      padding: const EdgeInsets.only(top: 8),
      children: [
        Section('On', [
          ListTile(leading: _icon(Icons.bluetooth, _blue), title: const Text('Bluetooth'), subtitle: const Text('3 phones in range')),
          ListTile(
            leading: _icon(Icons.cloud_outlined, _green),
            title: const Text('Internet relay'),
            subtitle: const Text('Can’t read messages'),
          ),
        ]),
        Section('Hide where you are', [
          SwitchListTile(
            secondary: _icon(Icons.layers_outlined, hues[0]),
            title: const Text('Send through Tor'),
            subtitle: const Text('The relay can’t see your address. Slower, and blocked on some networks.'),
            value: false,
            onChanged: (_) {},
          ),
        ]),
        Section('Your own radio', [
          ListTile(
            leading: _icon(Icons.cell_tower, hues[3]),
            title: const Text('LoRa radio'),
            subtitle: const Text('Kilometres without internet, text only'),
            trailing: const Text('Connect', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          ),
          ListTile(
            leading: _icon(Icons.satellite_alt, hues[5]),
            title: const Text('Satellite modem'),
            subtitle: const Text('About 109 letters a message. You pay the satellite company.'),
            trailing: const Text('Connect', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          ),
        ], note: 'In India, having a satellite modem without a licence can get you arrested.'),
      ],
    ),
  );
}

class _Extras extends StatelessWidget {
  const _Extras();
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(leading: const Icon(Icons.arrow_back_ios_new, size: 22), title: const Text('Extras')),
    body: ListView(
      padding: const EdgeInsets.only(top: 8),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 4, 28, 22),
          child: _big('Nothing here runs unless you turn it on', size: 26, align: TextAlign.left),
        ),
        Section('On this phone only', [
          SwitchListTile(
            secondary: _icon(Icons.subtitles_outlined, hues[1]),
            title: const Text('Write out voice notes'),
            subtitle: const Text('Downloads about 35 MB for each language. The sound never leaves the phone.'),
            value: false,
            onChanged: (_) {},
          ),
        ]),
        Section('Leaves this phone', [
          ListTile(
            leading: _icon(Icons.extension_outlined, hues[4]),
            title: const Text('Connect your own AI tool'),
            subtitle: const Text('Over MCP. You pick the chats, one by one.'),
            trailing: const Icon(Icons.chevron_right),
          ),
        ], note: 'What you share with a tool is no longer private, and the other person gets told. $appName itself has no AI in chats.'),
      ],
    ),
  );
}
