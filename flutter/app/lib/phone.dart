import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:camera/camera.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:zxing2/qrcode.dart';

import 'languages.dart';

typedef Picked = ({Uint8List data, String name, String mime});

/// Every use of the phone beyond the engine: camera, microphone, sound, files
/// and other apps. Tests put their own in [on].
class Phone {
  static Phone on = Phone();

  /// Sends the picked file as it is. Throws `TooBig` before reading a large one.
  Future<Picked?> pickFile() async {
    final x = await openFile();
    if (x == null) return null;
    if (await x.length() > maxFile) throw const FileTooBig();
    return (data: await x.readAsBytes(), name: x.name, mime: x.mimeType ?? mimeOf(x.name));
  }

  /// Re-encoding drops the place and camera details from a photo.
  Future<List<Uint8List>> pickPhotos() async {
    final all = await ImagePicker().pickMultiImage(
      maxWidth: 2048,
      maxHeight: 2048,
      imageQuality: 85,
      limit: 10,
      requestFullMetadata: false,
    );
    return [for (final x in all.take(10)) await x.readAsBytes()];
  }

  Future<Uint8List?> takePhoto() async {
    final x = await ImagePicker().pickImage(
      source: ImageSource.camera,
      maxWidth: 2048,
      maxHeight: 2048,
      imageQuality: 85,
      requestFullMetadata: false,
    );
    return x?.readAsBytes();
  }

  Future<bool> openLink(Uri link) => launchUrl(link, mode: LaunchMode.externalApplication);

  Future<void> shareText(String text, Rect from) => SharePlus.instance.share(ShareParams(text: text, sharePositionOrigin: from));

  /// Hands a file to another app, or to the phone's own storage. It lies open
  /// in this app's folder until the sheet closes.
  Future<void> shareFile(Uint8List data, String name, String mime, Rect from) async {
    final dir = await _scratch();
    final file = File('${dir.path}/${safeName(name)}');
    try {
      await file.writeAsBytes(data);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: mime)],
          sharePositionOrigin: from,
        ),
      );
    } finally {
      // The other app may still be reading it. [tidy] removes it at the next start.
      if (Platform.isIOS && await dir.exists()) await dir.delete(recursive: true);
    }
  }

  /// Null if the microphone was refused.
  Future<Recording?> record() async {
    final r = AudioRecorder();
    if (!await r.hasPermission()) {
      await r.dispose();
      return null;
    }
    final path = '${(await _scratch()).path}/note.m4a';
    await r.start(const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 32000, sampleRate: 24000, numChannels: 1), path: path);
    return MicRecording(r, path);
  }

  Sound play(Uint8List data, String mime) => SpeakerSound(data, mime);

  /// Whether a Codeword server answers at [url], which ends with its key.
  Future<bool> isServer(String url) async {
    final web = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final r = await (await web.getUrl(Uri.parse('$url/'))).close().timeout(const Duration(seconds: 10));
      if (r.statusCode != 200) return false;
      final said = <int>[];
      await for (final d in r.timeout(const Duration(seconds: 10))) {
        said.addAll(d);
        if (said.length >= 8) break;
      }
      return String.fromCharCodes(said.take(8)) == 'Codeword';
    } on Exception {
      return false;
    } finally {
      web.close(force: true);
    }
  }

  /// Where language files are kept.
  Future<String> wordsPath(String file) async => '${(await getApplicationSupportDirectory()).path}/voice/$file';

  Future<bool> hasWords(String file) async => await File(await wordsPath(file)).exists();

  /// Fetches one language file and checks it before it is ever opened.
  Future<void> getWords(String file, void Function(int bytes) onBytes) async {
    final (size, sum) = packs[file]!;
    final to = await wordsPath(file);
    final zip = File('$to.gz'), open = File('$to.new');
    await zip.parent.create(recursive: true);
    final web = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final r = await (await web.getUrl(Uri.parse('$wordsFrom$file.gz'))).close();
      if (r.statusCode != 200) throw HttpException('${r.statusCode}');
      var got = 0;
      await r
          .timeout(const Duration(seconds: 30))
          .map((d) {
            got += d.length;
            if (got > size) throw const HttpException('too long');
            onBytes(d.length);
            return d;
          })
          .pipe(zip.openWrite());
      if ('${await sha256.bind(zip.openRead()).first}' != sum) throw const HttpException('not the right file');
      await zip.openRead().transform(gzip.decoder).pipe(open.openWrite());
      await open.rename(to);
    } finally {
      web.close(force: true);
      for (final f in [zip, open]) {
        if (await f.exists()) await f.delete();
      }
    }
  }

  Future<void> dropWords() async {
    final d = File(await wordsPath('x')).parent;
    if (await d.exists()) await d.delete(recursive: true);
  }

  Widget scanner(void Function(String code) onCode, VoidCallback onRefused) => CodeCamera(onCode, onRefused);

  /// Removes what a crash or another app left behind.
  Future<void> tidy() async {
    final d = Directory('${(await getTemporaryDirectory()).path}/open');
    if (await d.exists()) await d.delete(recursive: true);
  }

  Future<Directory> _scratch() async {
    final n = DateTime.now().microsecondsSinceEpoch;
    return Directory('${(await getTemporaryDirectory()).path}/open/$n').create(recursive: true);
  }
}

const maxFile = 16 << 20;

class FileTooBig implements Exception {
  const FileTooBig();
}

/// A file name from someone else, made safe to use in a folder.
String safeName(String name) {
  final n = name.replaceAll(RegExp(r'[/\\:\x00-\x1f\u200e\u200f\u202a-\u202e\u2066-\u2069]'), '_').replaceAll(RegExp(r'^\.+'), '_').trim();
  if (n.isEmpty) return 'file';
  return n.length <= 100 ? n : n.substring(n.length - 100);
}

String mimeOf(String name) => switch (name.split('.').last.toLowerCase()) {
  'pdf' => 'application/pdf',
  'jpg' || 'jpeg' => 'image/jpeg',
  'png' => 'image/png',
  'gif' => 'image/gif',
  'mp4' => 'video/mp4',
  'mov' => 'video/quicktime',
  'mp3' => 'audio/mpeg',
  'm4a' => 'audio/mp4',
  'txt' => 'text/plain',
  'zip' => 'application/zip',
  'docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  _ => 'application/octet-stream',
};

abstract class Recording {
  /// How loud it is, from 0 to 1, about ten times a second.
  Stream<double> get levels;
  Future<void> pause();
  Future<void> resume();
  Future<Uint8List?> finish();
  Future<void> cancel();
}

class MicRecording implements Recording {
  MicRecording(this._mic, this._path);
  final AudioRecorder _mic;
  final String _path;

  @override
  late final Stream<double> levels = _mic
      .onAmplitudeChanged(const Duration(milliseconds: 100))
      .map((a) => a.current.isFinite ? ((a.current + 50) / 50).clamp(0.0, 1.0) : 0.0);
  @override
  Future<void> pause() => _mic.pause();
  @override
  Future<void> resume() => _mic.resume();
  @override
  Future<Uint8List?> finish() async {
    try {
      await _mic.stop();
      final f = File(_path);
      return await f.exists() ? await f.readAsBytes() : null;
    } finally {
      await _clean();
    }
  }

  @override
  Future<void> cancel() async {
    try {
      await _mic.stop();
    } finally {
      await _clean();
    }
  }

  Future<void> _clean() async {
    await _mic.dispose();
    final d = File(_path).parent;
    if (await d.exists()) await d.delete(recursive: true);
  }
}

abstract class Sound {
  Stream<Duration> get position;
  Stream<void> get done;
  Future<void> start();
  Future<void> pause();
  Future<void> resume();
  Future<void> seek(Duration to);
  Future<void> dispose();
}

class SpeakerSound implements Sound {
  SpeakerSound(this._data, this._mime);
  final Uint8List _data;
  final String _mime;
  final _p = AudioPlayer();
  @override
  Stream<Duration> get position => _p.onPositionChanged;
  @override
  Stream<void> get done => _p.onPlayerComplete;
  @override
  Future<void> start() => _p.play(BytesSource(_data, mimeType: _mime));
  @override
  Future<void> pause() => _p.pause();
  @override
  Future<void> resume() => _p.resume();
  @override
  Future<void> seek(Duration to) => _p.seek(to);
  @override
  Future<void> dispose() => _p.dispose();
}

/// Brightness straight from the camera, without a colour copy.
class _Grey extends LuminanceSource {
  _Grey(this._d, int w, int h) : super(w, h);
  final Int8List _d;
  @override
  Int8List getRow(int y, Int8List? row) {
    final r = row != null && row.length >= width ? row : Int8List(width);
    r.setRange(0, width, _d, y * width);
    return r;
  }

  @override
  Int8List getMatrix() => _d;
}

/// The middle square of a camera picture, as brightness.
({Int8List grey, int side}) middle(Uint8List bytes, int width, int height, int perRow, int perPixel) {
  final side = math.min(width, height);
  final left = (width - side) ~/ 2, top = (height - side) ~/ 2;
  final out = Int8List(side * side);
  // In BGRA the green byte is close enough to brightness.
  final shift = perPixel == 4 ? 1 : 0;
  for (var y = 0; y < side; y++) {
    var from = (top + y) * perRow + left * perPixel + shift;
    for (var x = 0; x < side; x++, from += perPixel) {
      out[y * side + x] = bytes[from];
    }
  }
  return (grey: out, side: side);
}

String? readCode(({Int8List grey, int side}) p) {
  try {
    return QRCodeReader().decode(BinaryBitmap(HybridBinarizer(_Grey(p.grey, p.side, p.side)))).text;
  } catch (_) {
    return null;
  }
}

/// Shows the camera and reads codes. Written here so that no closed scanner
/// library from Google sits in the app.
class CodeCamera extends StatefulWidget {
  const CodeCamera(this.onCode, this.onRefused, {super.key});
  final void Function(String code) onCode;
  final VoidCallback onRefused;

  @override
  State<CodeCamera> createState() => _CodeCameraState();
}

class _CodeCameraState extends State<CodeCamera> {
  CameraController? _c;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      final all = await availableCameras();
      final back = all.where((c) => c.lensDirection == CameraLensDirection.back).firstOrNull ?? all.first;
      final c = CameraController(
        back,
        ResolutionPreset.high,
        enableAudio: false,
        imageFormatGroup: Platform.isIOS ? ImageFormatGroup.bgra8888 : ImageFormatGroup.yuv420,
      );
      await c.initialize();
      if (!mounted) return await c.dispose();
      setState(() => _c = c);
      await c.startImageStream(_look);
    } catch (_) {
      if (mounted) widget.onRefused();
    }
  }

  Future<void> _look(CameraImage i) async {
    if (_busy) return;
    _busy = true;
    try {
      final p = i.planes.first;
      final text = await compute(readCode, middle(p.bytes, i.width, i.height, p.bytesPerRow, p.bytesPerPixel ?? (Platform.isIOS ? 4 : 1)));
      if (text != null && mounted) widget.onCode(text);
    } finally {
      _busy = false;
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c == null) return const ColoredBox(color: Colors.black);
    final s = c.value.previewSize!;
    return FittedBox(
      fit: BoxFit.cover,
      child: SizedBox(width: s.shortestSide, height: s.longestSide, child: CameraPreview(c)),
    );
  }
}
