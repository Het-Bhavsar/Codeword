import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'home.dart';
import 'look.dart';
import 'start.dart';
import 'store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['Gabarito'], await rootBundle.loadString('assets/Gabarito-OFL.txt'));
  });
  runApp(MeshApp(ChatStore()..begin()));
}

class MeshApp extends StatelessWidget {
  const MeshApp(this.store, {super.key});

  final ChatStore store;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: store,
    builder: (context, _) => MaterialApp(
      title: appName,
      debugShowCheckedModeBanner: false,
      theme: themeFor(Brightness.light),
      darkTheme: themeFor(Brightness.dark),
      themeMode: ThemeMode.values.byName(store.look),
      // A new key drops every open screen when the app locks.
      key: ValueKey(store.stage),
      home: switch (store.stage) {
        Stage.loading => LoadingPage(store),
        Stage.welcome => WelcomePage(store),
        Stage.locked => LockPage(store),
        Stage.ready => HomePage(store),
      },
    ),
  );
}
