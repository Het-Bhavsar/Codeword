import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mesh_ble/mesh_ble.dart';

import 'home.dart';
import 'look.dart';
import 'motion.dart';
import 'people.dart';
import 'phone.dart';
import 'store.dart';

// Voice notes. Length and loudness travel in the file's name, which is as
// encrypted as the sound, so that the bars show before it has arrived.

const _bars = 36;
final _voiceName = RegExp(r'^voice-(\d{1,4})-([0-9a-z]{36})\.m4a$');

String voiceName(Duration length, List<double> levels) {
  final bars = [
    for (var i = 0; i < _bars; i++)
      () {
        if (levels.isEmpty) return 0;
        final from = i * levels.length ~/ _bars, to = math.max(from + 1, (i + 1) * levels.length ~/ _bars);
        return (levels.sublist(from, to).reduce(math.max) * 35).round().clamp(0, 35);
      }(),
  ];
  return 'voice-${length.inSeconds.clamp(1, 9999)}-${[for (final b in bars) b.toRadixString(36)].join()}.m4a';
}

({Duration length, List<double> bars})? voiceOf(Attachment? f) {
  final m = f == null || !f.mime.startsWith('audio/') ? null : _voiceName.firstMatch(f.name);
  if (m == null) return null;
  return (length: Duration(seconds: int.parse(m[1]!)), bars: [for (final c in m[2]!.split('')) int.parse(c, radix: 36) / 35]);
}

String clockOf(Duration d) => '${d.inMinutes}:${'${d.inSeconds % 60}'.padLeft(2, '0')}';

/// Plays one sound at a time.
class Player extends ChangeNotifier {
  static final Player one = Player();
  Attachment? now;
  bool isPlaying = false;
  Duration at = Duration.zero;
  Sound? _sound;
  final _subs = <StreamSubscription<void>>[];
  int _turn = 0;

  Future<void> toggle(ChatStore s, Attachment f) async {
    if (now == f && _sound != null) {
      isPlaying = !isPlaying;
      notifyListeners();
      return isPlaying ? _sound!.resume() : _sound!.pause();
    }
    await stop();
    final turn = ++_turn;
    now = f;
    isPlaying = true;
    notifyListeners();
    final data = await s.file(f.stored!);
    if (turn != _turn) return;
    if (data == null) return stop();
    final sound = _sound = Phone.on.play(data, f.mime);
    _subs
      ..add(
        sound.position.listen((p) {
          at = p;
          notifyListeners();
        }),
      )
      ..add(sound.done.listen((_) => stop()));
    try {
      await sound.start();
    } catch (_) {
      if (turn == _turn) await stop();
      rethrow;
    }
  }

  Future<void> seek(Attachment f, double part, Duration length) async {
    if (now == f) await _sound?.seek(length * part.clamp(0, 1));
  }

  Future<void> stop() async {
    _turn++;
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    final old = _sound;
    _sound = null;
    now = null;
    isPlaying = false;
    at = Duration.zero;
    notifyListeners();
    await old?.dispose();
  }
}

class Wave extends StatelessWidget {
  const Wave(this.bars, this.color, {super.key, this.played = 1, this.height = 34});
  final List<double> bars;
  final Color color;
  final double played, height;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        for (final (i, b) in bars.indexed)
          Flexible(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 3.4),
              margin: const EdgeInsets.symmetric(horizontal: .5),
              height: height * (.12 + .88 * b),
              decoration: BoxDecoration(
                color: color.withValues(alpha: i / bars.length < played ? 1 : .32),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
      ],
    ),
  );
}

class VoiceRow extends StatelessWidget {
  const VoiceRow(this.store, this.msg, {super.key, required this.color, required this.button, required this.onButton});
  final ChatStore store;
  final Msg msg;
  final Color color, button, onButton;

  Attachment get file => msg.file!;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Player.one,
    builder: (context, _) {
      final v = voiceOf(file)!;
      final p = Player.one;
      final mine = p.now == file;
      final played = mine ? (p.at.inMilliseconds / v.length.inMilliseconds).clamp(0.0, 1.0) : 1.0;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: SizedBox(
          width: 250,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                spacing: 11,
                children: [
                  Press(
                    tooltip: mine && p.isPlaying ? 'Pause' : 'Play',
                    onTap: file.stored == null
                        ? null
                        : () => p.toggle(store, file).catchError((Object _) {
                            if (context.mounted) toast(context, 'This voice note can’t be played.');
                          }),
                    child: Morph(
                      mine && p.isPlaying ? const Petal(8, .07) : const Petal(6, .1),
                      color: button,
                      size: 46,
                      child: Icon(
                        file.stored == null
                            ? (file.isElsewhere ? Icons.smartphone : Icons.hourglass_empty)
                            : mine && p.isPlaying
                            ? Icons.pause
                            : Icons.play_arrow,
                        color: onButton,
                        size: 27,
                      ),
                    ),
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) => GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: mine ? (d) => p.seek(file, d.localPosition.dx / box.maxWidth, v.length) : null,
                        child: Wave(v.bars, color, played: played),
                      ),
                    ),
                  ),
                  Text(
                    clockOf(mine ? p.at : v.length),
                    style: TextStyle(fontSize: 14, color: color, fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ],
              ),
              ?_said(context),
            ],
          ),
        ),
      );
    },
  );

  Widget? _said(BuildContext context) {
    final said = msg.words;
    if (said != null) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(said.isEmpty ? 'No words understood' : said, style: TextStyle(fontSize: 16.5, height: 1.3, color: color)),
      );
    }
    if (store.language == null || file.stored == null) return null;
    final busy = store.writing.contains(msg);
    return TextButton(
      style: TextButton.styleFrom(foregroundColor: color, padding: EdgeInsets.zero, minimumSize: const Size(0, 40)),
      onPressed: busy
          ? null
          : () => store.writeOut(msg).catchError((Object _) {
              if (context.mounted) toast(context, 'This voice note can’t be written out.');
            }),
      child: Text(
        busy ? 'Writing it out…' : 'Write it out',
        style: TextStyle(color: color, fontWeight: FontWeight.w700),
      ),
    );
  }
}

typedef VoiceNote = ({Uint8List data, String name});

/// Fills the chat while someone speaks. Gives back the note, or nothing.
class RecordPage extends StatefulWidget {
  const RecordPage(this.recording, {super.key, required this.hue});
  final Recording recording;
  final Color hue;

  @override
  State<RecordPage> createState() => _RecordPageState();
}

class _RecordPageState extends State<RecordPage> with WidgetsBindingObserver {
  /// At 32 kbit a second this stays far below the size limit.
  static const _longest = Duration(minutes: 15);
  final _levels = <double>[];
  final _clock = Stopwatch()..start();
  late final StreamSubscription<double> _sub;
  bool _paused = false, _over = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sub = widget.recording.levels.listen((l) {
      if (_paused || _over) return;
      setState(() => _levels.add(l));
      if (_clock.elapsed >= _longest) _pause(true);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Never listens out of sight.
    if (state == AppLifecycleState.paused && !_paused) _pause(true);
  }

  Future<void> _pause(bool on) async {
    setState(() => _paused = on);
    on ? _clock.stop() : _clock.start();
    on ? await widget.recording.pause() : await widget.recording.resume();
  }

  Future<void> _end(bool send) async {
    if (_over) return;
    _over = true;
    _clock.stop();
    final nav = Navigator.of(context);
    if (!send) {
      await widget.recording.cancel();
      return nav.pop();
    }
    final data = await widget.recording.finish();
    nav.pop<VoiceNote>(data == null || data.isEmpty ? null : (data: data, name: voiceName(_clock.elapsed, _levels)));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub.cancel();
    // Locking closes every page.
    if (!_over) widget.recording.cancel().ignore();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hue = widget.hue, l = Look.of(context);
    final loud = _paused || _levels.isEmpty ? 0.0 : _levels.last;
    final full = _clock.elapsed >= _longest;
    final recent = _levels.length > 44 ? _levels.sublist(_levels.length - 44) : [...List.filled(44 - _levels.length, 0.0), ..._levels];
    Widget ring(Petal p, double size, double alpha, double grow) => AnimatedScale(
      scale: 1 + loud * grow,
      duration: ms(context, 120),
      child: Morph(
        p,
        color: hue.withValues(alpha: alpha),
        size: size,
      ),
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (did, _) => did ? null : _end(false),
      child: Scaffold(
        // The keyboard may still be closing.
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                flex: 5,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: SizedBox.square(
                    dimension: 330,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        ring(const Petal(9, .09), 270, .22, .2),
                        ring(const Petal(7, .1, .3), 212, .45, .14),
                        Morph(
                          const Petal(6, .1),
                          color: hue,
                          size: 158,
                          child: Icon(_paused ? Icons.pause : Icons.mic, size: 66, color: ink),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Text(
                clockOf(_clock.elapsed),
                textScaler: TextScaler.noScaling,
                style: const TextStyle(fontSize: 52, fontWeight: FontWeight.w800, fontFeatures: [FontFeature.tabularFigures()]),
              ),
              const SizedBox(height: 4),
              Text(
                full
                    ? 'That is the longest it can be.'
                    : _paused
                    ? 'Paused'
                    : 'Listening. Tap the arrow to send.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 17, color: l.faint),
              ),
              const Spacer(),
              Padding(padding: const EdgeInsets.symmetric(horizontal: 36), child: Wave(recent, l.text, height: 62)),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.fromLTRB(36, 0, 36, 20),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    RoundButton(Icons.delete_outline, tooltip: 'Delete', size: 62, onTap: () => _end(false)),
                    RoundButton(
                      _paused ? Icons.mic : Icons.pause,
                      tooltip: _paused ? 'Go on' : 'Pause',
                      size: 62,
                      onTap: full ? null : () => _pause(!_paused),
                    ),
                    Press(
                      tooltip: 'Send voice note',
                      onTap: () => _end(true),
                      child: Morph(
                        const Petal(6, .1),
                        color: hue,
                        size: 74,
                        child: const Icon(Icons.arrow_upward, size: 34, color: ink),
                      ),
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
}

// Photos and files.

Rect _from(BuildContext context) => placeOf(context)() ?? const Rect.fromLTWH(0, 0, 1, 1);

/// Hands it to another app, after a warning if it looks bad.
Future<void> shareOut(BuildContext context, ChatStore s, Msg m) async {
  final f = m.file!, from = _from(context);
  if (m.warnings.isNotEmpty) {
    final ok = await confirm(
      context,
      'Open it anyway?',
      'Something about this file looks wrong. Only go on if you asked for it, and you trust who sent it.',
      'Open anyway',
    );
    if (!ok || !context.mounted) return;
  }
  final data = await s.file(f.stored!);
  if (data == null) {
    if (context.mounted) toast(context, 'This file is not available.');
    return;
  }
  s.isPicking = true;
  try {
    await Phone.on.shareFile(data, voiceOf(f) == null ? f.name : 'voice note.m4a', f.mime, from);
  } finally {
    s.isPicking = false;
  }
}

class PhotoPage extends StatelessWidget {
  const PhotoPage(this.store, this.chat, this.m, {super.key, this.onReply});
  final ChatStore store;
  final Chat chat;
  final Msg m;
  final VoidCallback? onReply;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) {
      // It may vanish, or be deleted by its sender, while it is open.
      final gone = m.deleted || !chat.messages.contains(m);
      final loves = m.reactions[0] == '❤️';
      Widget button(IconData i, Color c, String tip, VoidCallback job) => Press(
        tooltip: tip,
        onTap: job,
        child: Morph(
          const Petal(6, .1),
          color: c,
          size: 62,
          child: Icon(i, color: ink, size: 29),
        ),
      );
      Future<void> tried(Future<void> Function() job) async {
        try {
          await job();
        } on MeshException {
          if (context.mounted) toast(context, 'That did not work.');
        }
      }

      return Scaffold(
        backgroundColor: const Color(0xFF0B110E),
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          foregroundColor: Colors.white,
          title: Text(
            '${store.nameOf(m.from)}, ${dayName(m.at, DateTime.now()).toLowerCase()} ${clock(context, m.at)}',
            style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.w600),
          ),
        ),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(36),
                    child: gone
                        ? const Center(
                            child: Text('This photo is gone.', style: TextStyle(color: Colors.white, fontSize: 18)),
                          )
                        : FutureBuilder(
                            future: store.file(m.file!.stored!),
                            builder: (context, r) => r.data == null
                                ? const SizedBox()
                                : InteractiveViewer(
                                    maxScale: 6,
                                    child: Center(
                                      child: Image.memory(
                                        r.data!,
                                        gaplessPlayback: true,
                                        semanticLabel: 'Photo',
                                        errorBuilder: (_, _, _) =>
                                            const Text('Photo could not be shown', style: TextStyle(color: Colors.white)),
                                      ),
                                    ),
                                  ),
                          ),
                  ),
                ),
                if (m.text.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(
                      m.text,
                      textAlign: TextAlign.center,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 18),
                    ),
                  ),
                const SizedBox(height: 16),
                if (!gone)
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      if (onReply != null)
                        button(Icons.reply, hues[1], 'Reply', () {
                          Navigator.pop(context);
                          onReply!();
                        }),
                      button(
                        loves ? Icons.favorite : Icons.favorite_border,
                        hues[0],
                        'Love it',
                        () => tried(() => store.react(chat, m, '❤️')),
                      ),
                      Builder(builder: (here) => button(Icons.ios_share, hues[2], 'Save or share', () => shareOut(here, store, m))),
                      button(Icons.delete_outline, hues[4], 'Delete for me', () async {
                        final nav = Navigator.of(context);
                        await tried(() => store.delete(chat, m, everywhere: false));
                        nav.pop();
                      }),
                    ],
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

// Links.

final _link = RegExp(r'(https?://[^\s<>"|`]+|(?<![\w@.-])(?:[\w-]+\.)+[a-z]{2,}(?:/[^\s<>"|`]*)?)', caseSensitive: false, unicode: true);

/// Where links are in [text], without the full stop or bracket after them.
List<({int start, int end, String link})> linksIn(String text) => [
  for (final m in _link.allMatches(text))
    if (m[0]!.replaceFirst(RegExp(r'''[.,)\]}!?;:'*_~]+$'''), '') case final l when l.contains('.'))
      (start: m.start, end: m.start + l.length, link: l),
];

/// Opens it in the browser, or stops first if the scan found something.
Future<void> openLink(BuildContext context, ChatStore s, String link) async {
  final MeshLink o;
  try {
    o = await s.mesh.readLink(link);
  } on MeshException {
    // Looked like a link, but its ending does not exist.
    return;
  }
  if (!context.mounted) return;
  final bad = o.warnings;
  final go = Uri.parse(o.url);
  if (bad.isEmpty) {
    final ok = await showModalBottomSheet<bool>(context: context, builder: (c) => _Leaving(o.front, o.owner));
    if (ok != true) return;
  } else {
    final ok = await Navigator.of(context)
        .push<bool>(GrowRoute<bool>(color: const Color(0xFFFF875C), builder: (_) => LinkPage(o.front, o.owner, bad)));
    if (ok != true) return;
  }
  if (!await Phone.on.openLink(go) && context.mounted) toast(context, 'No app here can open this link.');
}

Widget _address(BuildContext context, String front, String owner) => Text.rich(
  TextSpan(
    style: const TextStyle(fontSize: 19, height: 1.35),
    children: [
      TextSpan(
        text: front,
        style: TextStyle(color: Look.of(context).faint),
      ),
      TextSpan(
        text: owner,
        style: const TextStyle(fontWeight: FontWeight.w800),
      ),
    ],
  ),
);

class _Leaving extends StatelessWidget {
  const _Leaving(this.front, this.owner);
  final String front, owner;

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(24, 26, 24, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _address(context, front, owner),
          const SizedBox(height: 8),
          Text(
            'This opens your browser. The site will see your internet address.',
            style: TextStyle(fontSize: 16, height: 1.35, color: Look.of(context).faint),
          ),
          const SizedBox(height: 20),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Open link')),
        ],
      ),
    ),
  );
}

class LinkPage extends StatelessWidget {
  const LinkPage(this.front, this.owner, this.warnings, {super.key});
  final String front, owner;
  final List<String> warnings;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final bad = warnings.any((w) => w.startsWith('Danger'));
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(28, 12, 28, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Center(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      const Center(
                        child: PopIn(
                          scale: .2,
                          turn: -1,
                          curve: bouncy,
                          child: Morph(
                            Petal(8, .12),
                            color: Color(0xFFFF875C),
                            size: 130,
                            child: Icon(Icons.link_off, color: ink, size: 62),
                          ),
                        ),
                      ),
                      const SizedBox(height: 24),
                      Text(
                        bad ? 'This link looks dangerous' : 'Be careful with this link',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 29, height: 1.14, fontWeight: FontWeight.w800),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '${{for (final w in warnings) plainWarning(w)}.join('. ')}.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 17, height: 1.38, color: l.faint),
                      ),
                      const SizedBox(height: 22),
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(color: l.raised, borderRadius: BorderRadius.circular(26)),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _address(context, front, owner),
                            const SizedBox(height: 8),
                            Text(
                              'The bold part is who it belongs to. This was checked on your phone. Nobody was told.',
                              style: TextStyle(fontSize: 15.5, height: 1.35, color: l.faint),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton(onPressed: () => Navigator.pop(context, false), child: const Text('Don’t open it')),
              const SizedBox(height: 4),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text('Open it anyway', style: TextStyle(fontSize: 17, color: l.text)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// As the library gives them: `Danger: LookalikeLetters (paypa1.com)`.
String plainWarning(String w) => switch (RegExp(r': (\w+) ').firstMatch(w)?.group(1)) {
  'HiddenUser' || 'NamesABrandItIsNot' || 'LookalikeLetters' => 'This link pretends to be another site',
  'RunsCode' || 'DownloadsAProgram' => 'This link can install or run something',
  'BareAddress' || 'ShortenedLink' || 'FreeHosting' => 'You can’t tell who runs this link',
  'Program' || 'ArchiveWithProgram' => 'This file is a program',
  'DisguisedName' || 'NotWhatItClaims' => 'This file is not what its name says',
  'LockedArchive' => 'This file is locked, so it could not be checked',
  'Macros' || 'ActivePdf' || 'WebPage' => 'This file can run code when opened',
  _ => 'Something about this looks wrong',
};

// Everything shared in a chat.

class SharedPage extends StatefulWidget {
  const SharedPage(this.store, this.chat, {super.key});
  final ChatStore store;
  final Chat chat;

  @override
  State<SharedPage> createState() => _SharedPageState();
}

class _SharedPageState extends State<SharedPage> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: widget.store, builder: (context, _) => _page(context));

  Widget _page(BuildContext context) {
    final s = widget.store, c = widget.chat, l = Look.of(context), hue = hueFor(seedOf(c));
    final all = c.messages.reversed.where((m) => !m.deleted).toList();
    final files = all.where((m) => m.file?.stored != null).toList();
    final photos = files.where((m) => m.file!.isImage).toList();
    final voice = files.where((m) => voiceOf(m.file) != null).toList();
    final other = files.where((m) => !m.file!.isImage && voiceOf(m.file) == null).toList();
    final links = [
      for (final m in all)
        for (final k in linksIn(m.text)) (m, k.link),
    ];
    String when(Msg m) => '${s.nameOf(m.from)}, ${dayName(m.at, DateTime.now()).toLowerCase()}';
    Widget list(List<Widget> rows) =>
        ListView(padding: const EdgeInsets.only(top: 2), children: [if (rows.isNotEmpty) Section(null, rows)]);
    final (body, isEmpty) = switch (_tab) {
      0 => (
        GridView.builder(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 6, crossAxisSpacing: 6),
          itemCount: photos.length,
          itemBuilder: (context, i) => Builder(
            key: ObjectKey(photos[i]),
            builder: (here) => Press(
              label: 'Photo, ${when(photos[i])}',
              onTap: () =>
                  Navigator.of(context)
                      .push(GrowRoute<void>(from: placeOf(here), color: Colors.black, builder: (_) => PhotoPage(s, c, photos[i]))),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(i % 4 == 0 ? 58 : 22),
                child: FutureBuilder(
                  future: s.file(photos[i].file!.stored!),
                  builder: (_, r) => r.data == null
                      ? ColoredBox(color: l.raised)
                      : Image.memory(
                          r.data!,
                          fit: BoxFit.cover,
                          cacheWidth: 360,
                          gaplessPlayback: true,
                          errorBuilder: (_, _, _) => ColoredBox(color: l.raised),
                        ),
                ),
              ),
            ),
          ),
        ),
        photos.isEmpty,
      ),
      1 => (
        list([
          for (final m in voice)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  VoiceRow(s, m, color: l.text, button: hue, onButton: ink),
                  Text(when(m), style: TextStyle(fontSize: 14.5, color: l.faint)),
                ],
              ),
            ),
        ]),
        voice.isEmpty,
      ),
      2 => (
        list([
          for (final m in other)
            Builder(
              builder: (here) => ListTile(
                leading: Icon(m.warnings.isEmpty ? Icons.insert_drive_file_outlined : Icons.warning_amber_rounded),
                title: Text(safeName(m.file!.name), maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text('${sizeOf(m.file!)}, ${when(m)}'),
                onTap: () => shareOut(here, s, m),
              ),
            ),
        ]),
        other.isEmpty,
      ),
      _ => (
        list([
          for (final (m, link) in links)
            ListTile(
              leading: Icon(m.warnings.any((w) => w.contains('($link)')) ? Icons.warning_amber_rounded : Icons.link),
              title: Text(link, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: Text(when(m)),
              onTap: () => openLink(context, s, link),
            ),
        ]),
        links.isEmpty,
      ),
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Shared here')),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 14),
              child: Row(
                spacing: 8,
                children: [
                  for (final (i, t) in const ['Photos', 'Voice', 'Files', 'Links'].indexed)
                    Press(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _tab = i);
                      },
                      child: AnimatedContainer(
                        duration: ms(context, 220),
                        padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 11),
                        decoration: BoxDecoration(color: i == _tab ? hue : l.raised, borderRadius: BorderRadius.circular(22)),
                        child: Text(
                          t,
                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: i == _tab ? ink : l.text),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: isEmpty
                  ? Center(
                      child: Text('Nothing here yet', style: TextStyle(fontSize: 17, color: l.faint)),
                    )
                  : body,
            ),
          ],
        ),
      ),
    );
  }
}

String sizeOf(Attachment f) => f.size < 1 << 20 ? '${(f.size / 1024).ceil()} KB' : '${(f.size / (1 << 20)).toStringAsFixed(1)} MB';
