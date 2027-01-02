// The real engine behind the real screens: several phones in one test, a
// pretend Bluetooth between them, and real servers on this computer.
//
// First: cargo build --release -p mesh-node -p mesh-relay -p codeword-directory -p codeword-server

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' hide Size;
import 'package:flutter_test/flutter_test.dart';

import 'package:meshchat/look.dart';

import 'fake.dart';

final _target = Directory('../../target/release').absolute.path;
final _lib = DynamicLibrary.open('$_target/libmesh_node.so');

typedef _B = Pointer<Uint8>;
final _open = _lib
    .lookupFunction<Pointer<Void> Function(_B, Size, _B, Size, _B, Size, Uint64), Pointer<Void> Function(_B, int, _B, int, _B, int, int)>(
      'mesh_open',
    );
final _recover = _lib
    .lookupFunction<Pointer<Void> Function(_B, Size, _B, Size, _B, Size, Uint64), Pointer<Void> Function(_B, int, _B, int, _B, int, int)>(
      'mesh_recover',
    );
final _call = _lib
    .lookupFunction<
      _B Function(Pointer<Void>, Uint32, Uint64, Uint64, _B, Size, Pointer<Size>),
      _B Function(Pointer<Void>, int, int, int, _B, int, Pointer<Size>)
    >('mesh_call');
final _free = _lib.lookupFunction<Void Function(_B, Size), void Function(_B, int)>('mesh_free');
final _close = _lib.lookupFunction<Void Function(Pointer<Void>), void Function(Pointer<Void>)>('mesh_close');

_B _bytes(Arena a, List<int> d) => a<Uint8>(d.isEmpty ? 1 : d.length)..asTypedList(d.length).setAll(0, d);

List<int> _sized(List<int> d) => [...(ByteData(4)..setUint32(0, d.length)).buffer.asUint8List(), ...d];

/// Joins the phones.
class World {
  World(this.relay, this.names);
  final String relay, names;
  final phones = <Engine>[];
  final _wires = <(Engine, int), (Engine, int)>{};
  final _web = HttpClient();
  final _answers = <void Function()>[];

  /// Other addresses that lead to this computer.
  final also = <String, String>{};

  /// Every address that was asked, as the phones know it.
  final asked = <String>[];
  int _link = 1, ahead = 0;

  /// Everything that left a phone, as listeners and servers see it.
  final seen = BytesBuilder(copy: false);

  int get now => DateTime.now().millisecondsSinceEpoch ~/ 1000 + ahead;

  Engine phone(String name) {
    final e = Engine._(this, phones.length + 1)..begin(name);
    phones.add(e);
    return e;
  }

  void meet(Engine a, Engine b) {
    final (x, y) = (_link++, _link++);
    _wires[(a, x)] = (b, y);
    _wires[(b, y)] = (a, x);
    b._do(1, y, [0, 0, 182]);
    a._do(1, x, [1, 0, 182]);
  }

  /// Everyone walks away.
  void part() {
    final all = _wires.keys.toList();
    _wires.clear();
    for (final (p, link) in all) {
      p._do(3, link);
    }
  }

  void _write(Engine from, int link, Uint8List chunk) {
    seen.add(chunk);
    final to = _wires[(from, link)];
    if (to != null) _answers.add(() => to.$1._do(2, to.$2, chunk));
  }

  void _hangUp(Engine from, int link) {
    final to = _wires.remove((from, link));
    if (to == null) return;
    _wires.remove(to);
    to.$1._do(3, to.$2);
  }

  Future<void> _request(Engine e, int id, Uint8List d) async {
    final m = String.fromCharCodes(d, 1, 1 + d[0]);
    final n = d[1 + d[0]] << 8 | d[2 + d[0]];
    // The app comes with the addresses of the real servers.
    var url = String.fromCharCodes(d, 3 + d[0], 3 + d[0] + n);
    asked.add(url);
    for (final e in {homeRelay: relay, homeNames: names, ...also}.entries) {
      url = url.replaceFirst(e.key, e.value);
    }
    final body = Uint8List.sublistView(d, 3 + d[0] + n);
    seen
      ..add(utf8.encode(url))
      ..add(body);
    final node = e._node;
    Uint8List? answer;
    try {
      final r = await _web.openUrl(m, Uri.parse(url));
      if (m != 'GET') {
        r.contentLength = body.length;
        r.add(body);
      }
      final a = await r.close();
      final got = await a.fold(BytesBuilder(copy: false), (b, c) => b..add(c));
      if (a.statusCode == 200) answer = got.takeBytes();
      if (answer != null) seen.add(answer);
    } on IOException {
      // As without internet.
    }
    _answers.add(() {
      if (e._node == node && e.online) e._do(6, id, answer == null ? [0] : [1, ...answer]);
    });
  }

  /// Lets the phones, the servers and the screens work until [ok].
  Future<void> until(WidgetTester t, String what, bool Function() ok, {int tries = 200}) async {
    for (var i = 0; i < tries; i++) {
      await step(t, i);
      if (ok()) {
        await t.pumpAndSettle();
        return;
      }
      // Receipts take their time on purpose.
      if (i % 20 == 19) ahead += 20;
    }
    fail('never happened: $what');
  }

  /// One moment for everything. [i] counts them.
  Future<void> step(WidgetTester t, int i) async {
    if (i % 10 == 0) {
      for (final p in phones) {
        if (p._node != nullptr) p._do(4, p.online ? 1 : 0);
      }
    }
    for (final a in [..._answers]) {
      _answers.remove(a);
      a();
    }
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
    await t.pump(const Duration(milliseconds: 400));
  }

  void close() {
    for (final p in phones) {
      p.stop();
    }
    _web.close(force: true);
  }
}

/// One phone's engine and storage.
class Engine {
  Engine._(this.world, int n) : _key = List.filled(32, n);
  final World world;
  final List<int> _key;
  Pointer<Void> _node = nullptr;
  final disk = <String, Uint8List>{};
  Uint8List? backup;
  bool online = true;
  final events = <Map<String, dynamic>>[];
  void Function(String json)? screens;
  Object? _reply;
  Uint8List? _file;

  bool get isSetUp => disk.containsKey('state');

  void begin(String name) {
    if (_node != nullptr) return;
    final files = isSetUp ? [..._sized(disk['state']!), ..._sized(disk['vault']!), ...?disk['bulk']] : <int>[];
    _node = using((a) {
      final n = utf8.encode(name);
      return _open(_bytes(a, _key), 32, _bytes(a, files), files.length, _bytes(a, n), n.length, world.now);
    });
    if (_node == nullptr) throw StateError('the saved files do not open');
  }

  bool bringBack(String words, Uint8List file) {
    final w = utf8.encode(words);
    _node = using((a) => _recover(_bytes(a, _key), 32, _bytes(a, w), w.length, _bytes(a, file), file.length, world.now));
    return _node != nullptr;
  }

  void stop() {
    if (_node != nullptr) _close(_node);
    _node = nullptr;
  }

  void _do(int op, int number, [List<int> data = const []]) {
    if (_node == nullptr) return;
    final out = using((a) {
      final n = a<Size>();
      final p = _call(_node, op, number, world.now, _bytes(a, data), data.length, n);
      final d = Uint8List.fromList(p.asTypedList(n.value));
      _free(p, n.value);
      return d;
    });
    final v = ByteData.sublistView(out);
    for (var i = 0; i < out.length;) {
      final (kind, number, size) = (out[i], v.getUint64(i + 1), v.getUint32(i + 9));
      final d = Uint8List.sublistView(out, i + 13, i + 13 + size);
      i += 13 + size;
      switch (kind) {
        case 1:
          disk['state'] = d;
        case 2:
          world._write(this, number, d);
        case 3:
          world._hangUp(this, number);
        case 4:
          final json = utf8.decode(d);
          events.add(jsonDecode(json) as Map<String, dynamic>);
          screens?.call(json);
        case 5:
          _reply = utf8.decode(d);
        case 6:
          disk['vault'] = d;
        case 7:
          disk['bulk'] = d;
        case 8:
          disk['file_$number'] = d;
        case 9 when online:
          world._request(this, number, d);
        case 9:
          world._answers.add(() => _do(6, number, [0]));
        case 10:
          disk.clear();
          backup = null;
          stop();
        case 11:
          _file = d;
        case 12:
          backup = d;
      }
    }
  }

  String json(String command) {
    if (_node == nullptr) return '{"error":"NotStarted"}';
    _do(5, 0, utf8.encode(command));
    return _reply! as String;
  }

  dynamic cmd(String cmd, [Map<String, Object?> more = const {}]) {
    final r = jsonDecode(json(jsonEncode({'cmd': cmd, ...more}))) as Map<String, dynamic>;
    if (r['error'] != null) throw StateError('$cmd: ${r['error']}');
    return r['ok'];
  }

  String sendFile(String json, Uint8List file) {
    _do(8, 0, [..._sized(utf8.encode(json)), ...file]);
    return _reply! as String;
  }

  Uint8List? openFile(int number) {
    _file = null;
    final sealed = disk['file_$number'];
    if (sealed != null) _do(7, 0, sealed);
    return _file;
  }

  /// Texts that came in.
  Iterable<String> get texts => events.where((e) => e['type'] == 'message').map((e) => '${e['text']}');
}

/// The phone that the screens run on.
class RealPhone extends FakePhone {
  RealPhone(super.tester, this.engine) {
    final m = TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('mesh_ble'), _answer);
    m.setMockStreamHandler(
      const EventChannel('mesh_ble/events'),
      MockStreamHandler.inline(
        onListen: (_, s) {
          engine.screens = s.success;
        },
        onCancel: (_) {
          engine.screens = null;
        },
      ),
    );
  }
  final Engine engine;

  Future<Object?> _answer(MethodCall call) async {
    final a = call.arguments;
    switch (call.method) {
      case 'askPermissions':
        return true;
      case 'isSetUp':
        return engine.isSetUp;
      case 'start':
        engine.begin(a as String);
      case 'command':
        return engine.json(a as String);
      case 'sendFile':
        return engine.sendFile((a as List)[0] as String, a[1] as Uint8List);
      case 'openFile':
        return engine.openFile(a as int);
      case 'deleteFile':
        engine.disk.remove('file_$a');
      case 'hasBackup':
        return engine.backup != null;
      case 'exportBackup':
        return true;
      case 'pickBackup':
        return toBringBack;
      case 'recover':
        if (!engine.bringBack((a as List)[0] as String, (a[1] ?? engine.backup) as Uint8List)) {
          throw PlatformException(code: 'WrongWords');
        }
    }
    return null;
  }

  Uint8List? toBringBack;
}

/// Starts one of the servers, and gives its address.
Future<(Process, String)> server(String name) async {
  final s = await ServerSocket.bind('127.0.0.1', 0);
  final port = s.port;
  await s.close();
  final p = await Process.start('$_target/$name', ['127.0.0.1:$port']);
  // Its first line says that it listens.
  await p.stdout.transform(utf8.decoder).firstWhere((l) => l.contains('listening'));
  return (p, 'http://127.0.0.1:$port');
}

/// Starts a private server as if something in front of it had the address
/// `https://private.test`. Gives its join code and where it really is.
Future<(Process, String, String)> privateServer(Directory data) async {
  final s = await ServerSocket.bind('127.0.0.1', 0);
  final port = s.port;
  await s.close();
  final p = await Process.start('$_target/codeword-server', [
    ...['--behind', 'https://private.test'],
    ...['--listen', '127.0.0.1:$port'],
    ...['--data', data.path],
  ]);
  final said = StringBuffer();
  await p.stdout.transform(utf8.decoder).firstWhere((l) {
    said.write(l);
    return '$said'.contains('Listening');
  });
  final code = RegExp(r'codeword-server:\S+').firstMatch('$said')![0]!;
  return (p, code, 'http://127.0.0.1:$port');
}
