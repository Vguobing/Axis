import 'package:axis_client/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

Future<void> waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }
  fail('UI did not reach expected state: $finder');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('actual macOS client pairs and decides over real localhost API', (
    tester,
  ) async {
    const url = String.fromEnvironment('AXIS_TEST_URL');
    const invite = String.fromEnvironment('AXIS_TEST_PAIR');
    expect(url, isNotEmpty);
    expect(invite, isNotEmpty);
    await tester.pumpWidget(
      AxisApp(
        integratedMacChrome: true,
        autoLaunchLocalHost: false,
        requireManagedHostProof: false,
        useNativeCredential: true,
        credentialProvider: (_) async => invite,
      ),
    );
    await waitFor(tester, find.text('连接主机'));
    await tester.enterText(find.byType(TextField).first, url);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(FilledButton, '连接'));
    await waitFor(tester, find.text('已同步'));
    tester.printToConsole('QA synchronized');
    // An ordinary workspace conversation uses the disposable host's fixed
    // receipt: no external model, command, or user data.
    const message = 'Native macOS synthetic workspace send';
    final composer = find.byKey(const ValueKey('composer'));
    final send = find.byKey(const ValueKey('send'));
    await waitFor(tester, composer.hitTestable());
    await tester.enterText(composer, message);
    await tester.pump();
    await tester.ensureVisible(send);
    await tester.tap(send);
    await waitFor(tester, find.text(message, findRichText: true));
    await waitFor(
      tester,
      find.text('消息已保存到主机。', findRichText: true),
    );
    await waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.key == const ValueKey('composer') &&
            !widget.readOnly &&
            widget.canRequestFocus &&
            widget.controller?.text.isEmpty == true,
        description: 'confirmed send cleared and unlocked the composer',
      ),
    );
    expect(find.text(message, findRichText: true), findsOneWidget);
    tester.printToConsole('QA send confirmed, draft cleared');

    // The legacy overflow item has moved to Settings > Connections.
    final settings = find.byKey(
      const ValueKey('axis-workspace-bottom-settings'),
    );
    await waitFor(tester, settings.hitTestable());
    await tester.tap(settings);
    tester.printToConsole('QA settings opened');
    await tester.pumpAndSettle();
    final connections = find.byKey(
      const ValueKey('axis-settings-section-connection'),
    );
    await waitFor(tester, connections.hitTestable());
    await tester.tap(connections);
    await tester.pumpAndSettle();
    final developer = find.byKey(const ValueKey('axis-settings-developer'));
    await waitFor(tester, developer.hitTestable());
    await tester.tap(developer);
    tester.printToConsole('QA developer tools opened');
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('待审批'));
    expect(find.text('待审批'), findsNWidgets(2));
    await tester.ensureVisible(find.widgetWithText(OutlinedButton, '拒绝').first);
    await tester.tap(find.widgetWithText(OutlinedButton, '拒绝').first);
    await waitFor(tester, find.text('确认拒绝'));
    await tester.tap(find.widgetWithText(FilledButton, '确认'));
    await waitFor(tester, find.text('已拒绝'));
    await tester.ensureVisible(find.widgetWithText(FilledButton, '批准').last);
    await tester.tap(find.widgetWithText(FilledButton, '批准').last);
    await waitFor(tester, find.text('确认批准'));
    await tester.tap(find.widgetWithText(FilledButton, '确认'));
    await waitFor(tester, find.text('已执行标记'));
    expect(find.text('执行次数: 1 · Rev 1'), findsOneWidget);
    tester.printToConsole('QA approvals confirmed');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
