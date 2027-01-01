import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshchat/help.dart';

import 'app_test.dart' show end, launch;

Future<void> hold(WidgetTester tester, Duration time) async {
  await tester.ensureVisible(find.textContaining('Hold for'));
  await tester.pump();
  final g = await tester.startGesture(tester.getCenter(find.textContaining('Hold for')));
  await tester.pump();
  await tester.pump(time);
  await g.up();
  await tester.pump();
  await tester.pump(const Duration(seconds: 4));
}

void main() {
  testWidgets('a locked phone can call for help, only after a long hold, and end it', (tester) async {
    final (phone, store) = await launch(
      tester,
      (p) => p
        ..pin = '123456'
        ..hasPin = true
        ..name = ''
        ..locked = true,
    );
    await tester.tap(find.text('Call for help'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Trapped'));
    await tester.enterText(find.byType(TextField), 'Lift, 2nd floor');
    await hold(tester, const Duration(seconds: 1));
    expect(phone.sent('help_call'), isEmpty);
    await hold(tester, const Duration(milliseconds: 3100));
    final c = phone.sent('help_call').single;
    expect((c['reason'], c['place'], c['name']), (2, 'Lift, 2nd floor', ''));
    expect(find.text('Calling for help'), findsOneWidget);
    phone.helps.single['coming'] = ['Ben', ''];
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(find.text('On their way: Ben, someone'), findsOneWidget);
    await tester.ensureVisible(find.text('I’m OK now'));
    await tester.tap(find.text('I’m OK now'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(phone.helps, isEmpty);
    expect(find.text('Call for help nearby'), findsOneWidget);
    await end(tester, store);
  });

  testWidgets('a call from a stranger covers the screen once, and can be turned off', (tester) async {
    final (phone, store) = await launch(tester);
    phone.helps.add(phone.help(name: 'Imran', place: 'Blue gate', reason: 1));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('Someone nearby sees a fire'), findsOneWidget);
    expect(find.textContaining('could be a false call'), findsOneWidget);
    await tester.ensureVisible(find.text('I’m going to help'));
    await tester.tap(find.text('I’m going to help'));
    await tester.pumpAndSettle();
    expect(phone.sent('help_come').single['name'], 'Asha');
    expect(find.byType(HelpComing), findsNothing);
    await tester.pump(const Duration(seconds: 4));
    expect(find.byType(HelpComing), findsNothing);

    await store.setHelpOn(false);
    phone.helps.add(phone.help(name: 'Other', reason: 200));
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.byType(HelpComing), findsNothing);
    await store.setHelpOn(true);
    await tester.pumpAndSettle();
    expect(find.text('Someone nearby needs help'), findsOneWidget);
    await tester.ensureVisible(find.text('Close'));
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(phone.sent('help_come'), hasLength(1));
    await end(tester, store);
  });
}
