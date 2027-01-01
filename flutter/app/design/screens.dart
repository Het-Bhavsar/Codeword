// Screens that are designed but not built. Nothing here is in the app: it is
// drawn by `test/board.dart` with the app's own parts, so that a screen can
// move into `lib/` once its feature works.

import 'package:material_ui/material_ui.dart';
import 'package:meshchat/look.dart';
import 'package:meshchat/motion.dart';
import 'package:meshchat/people.dart';

/// File name, title, what is missing, and the screen.
final List<(String, String, String, WidgetBuilder)> designed = [
  ('passkey', 'Passkey instead of words', 'Needs a web address we own, and probably Apple’s paid account.', (_) => const _Passkey()),
  ('username', 'Pick a username', 'Needs a second server, and legal clearance in India.', (_) => const _Username()),
  ('found', 'Found by username', 'Needs the username server.', (_) => const _Found()),
  ('reach', 'Your own radio', 'LoRa and satellite need hardware to build and test with.', (_) => const _Reach()),
];

const _green = Color(0xFF35C884), _blue = Color(0xFF5BAEFF);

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
