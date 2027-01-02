import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'devices.dart';
import 'help.dart';
import 'home.dart';
import 'look.dart';
import 'move.dart';
import 'setup.dart';
import 'start.dart';
import 'store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['Gabarito'], await rootBundle.loadString('assets/Gabarito-OFL.txt'));
  });
  // Too low for the PIN keys and the chat. Tablets turn freely.
  final view = WidgetsBinding.instance.platformDispatcher.views.first;
  if (view.physicalSize.shortestSide / view.devicePixelRatio < 600) {
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]).ignore();
  }
  runApp(MeshApp(ChatStore()..begin()));
}

class MeshApp extends StatefulWidget {
  const MeshApp(this.store, {super.key});

  final ChatStore store;

  @override
  State<MeshApp> createState() => _MeshAppState();
}

/// Keeps what is read and tapped in a column on tablets and sideways phones.
/// Colours still fill the screen, because only the safe area gets narrower.
class _Column extends StatelessWidget {
  const _Column(this.child);
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final q = MediaQuery.of(context);
    final side = (q.size.width - 640) / 2;
    EdgeInsets inset(EdgeInsets p) => p.copyWith(left: math.max(p.left, side), right: math.max(p.right, side));
    return MediaQuery(
      data: q.copyWith(padding: inset(q.padding), viewPadding: inset(q.viewPadding)),
      child: child,
    );
  }
}

class _MeshAppState extends State<MeshApp> with WidgetsBindingObserver {
  bool _covered = false;

  ChatStore get store => widget.store;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        // Uncovers only once it is known whether to lock.
        store.returned().whenComplete(() => mounted ? setState(() => _covered = false) : null);
      case AppLifecycleState.inactive:
        setState(() => _covered = true);
      case AppLifecycleState.hidden || AppLifecycleState.paused:
        store.left();
      case AppLifecycleState.detached:
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) => MaterialApp(
      title: appName,
      debugShowCheckedModeBanner: false,
      theme: themeFor(Brightness.light),
      darkTheme: themeFor(Brightness.dark),
      themeMode: ThemeMode.values.byName(store.look),
      // Hides the chats in the list of open apps.
      builder: (context, child) => Stack(
        children: [
          _Column(child!),
          if (store.newHelp case final call?) Positioned.fill(child: _Column(HelpComing(store, call, key: ValueKey(call.id)))),
          if (_covered && store.stage == Stage.ready && (store.status?.hasPin ?? false))
            Positioned.fill(
              child: ColoredBox(
                color: Look.of(context).page,
                child: const Center(child: Cluster(size: 150, isStill: true)),
              ),
            ),
        ],
      ),
      // A new key drops every open screen when the app locks.
      key: ValueKey(store.stage),
      home: switch (store.stage) {
        Stage.loading => LoadingPage(store),
        Stage.welcome => WelcomePage(store),
        Stage.linking => NewDevicePage(store),
        Stage.arriving => NewPhonePage(store),
        Stage.arrived => ArrivedPage(store),
        Stage.leaving => OldPhonePage(store),
        Stage.setup => SetupPage(store),
        Stage.locked => LockPage(store),
        Stage.ready => HomePage(store),
      },
    ),
  );
}
