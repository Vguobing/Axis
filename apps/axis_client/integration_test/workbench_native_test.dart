import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:axis_client/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

Future<void> waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 135; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 120)),
    );
  }
  fail('Expected native UI state not reached: $finder');
}

Future<void> tapVisible(WidgetTester tester, Finder finder) async {
  await waitFor(tester, finder);
  await tester.ensureVisible(finder.first);
  await tester.tap(finder.first);
  await tester.pump();
}

Future<void> approvals(WidgetTester tester) async {
  if (find.text('审批与结果').evaluate().isNotEmpty) return;
  final mobile = find.text('审批');
  if (mobile.evaluate().isNotEmpty) {
    await tapVisible(tester, mobile.last);
  } else {
    await tapVisible(tester, find.textContaining('审批 ('));
  }
  await waitFor(tester, find.text('审批与结果'));
}

Future<void> send(WidgetTester tester, String message) async {
  final field = find.byKey(const ValueKey('composer'));
  await tester.ensureVisible(field);
  await tester.enterText(field, message);
  await tester.pump();
  expect(
    tester.widget<FilledButton>(find.byKey(const ValueKey('send'))).onPressed,
    isNotNull,
  );
  await tapVisible(tester, find.byKey(const ValueKey('send')));
  // Wait for the server-generated user bubble (not for the editor text).
  await waitFor(tester, find.text(message).hitTestable());
  for (var i = 0; i < 100; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (find.text('本地演练回执', findRichText: true).evaluate().isNotEmpty) break;
    if (find.textContaining('本地演练回执').evaluate().isNotEmpty) break;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
  }
  expect(find.textContaining('本地演练回执'), findsWidgets);
}

/// Screenshot pixels are produced by the real native Flutter engine using only
/// the isolated QA host's synthetic conversations. Never capture credentials.
Future<void> capture(
  WidgetTester tester,
  GlobalKey boundaryKey,
  String name,
) async {
  const folder = String.fromEnvironment('AXIS_QA_SCREENSHOT_DIR');
  if (folder.isEmpty) return;
  await tester.pumpAndSettle();
  await tester.runAsync(() async {
    final boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1.0);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      final bytes = png!.buffer.asUint8List();
      // The Flutter simulator runner may uninstall the disposable app before
      // the host can read its sandbox. Export the synthetic PNG as bounded
      // chunks through the QA test process, not a production network endpoint.
      if (Platform.isIOS) {
        final encoded = base64Encode(bytes);
        const size = 1536;
        final count = (encoded.length / size).ceil();
        for (var i = 0; i < count; i++) {
          final end = (i + 1) * size < encoded.length
              ? (i + 1) * size
              : encoded.length;
          debugPrintSynchronously(
            'QA_RENDER_CAPTURE_DATA: $name|$i|$count|${encoded.substring(i * size, end)}',
          );
        }
      } else {
        final dir = Directory.systemTemp;
        await dir.create(recursive: true);
        final output = File('${dir.path}/axis-qa-$name.png');
        await output.writeAsBytes(bytes, flush: true);
        debugPrint('QA_RENDER_CAPTURE_PATH: $name|${output.path}');
      }
    } finally {
      image.dispose();
    }
  });
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Integration binding owns the real platform view. Do not manually tear down
  // the Flutter semantics tree after observing the actual application result.
  testWidgets('native workbench same real local host across device clients', (
    tester,
  ) async {
    const url = String.fromEnvironment('AXIS_TEST_URL');
    const credential = String.fromEnvironment('AXIS_TEST_CREDENTIAL');
    const phase = String.fromEnvironment('AXIS_TEST_PHASE');
    expect(url, isNotEmpty);
    expect(credential, isNotEmpty);
    final phone = phase == 'ios';
    final captureKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: captureKey,
        child: AxisApp(
          integratedMacChrome: Platform.isMacOS,
          requireManagedHostProof: false,
          autoLaunchLocalHost: false,
          initialAddress: url,
          useNativeCredential: !phone,
          credentialProvider: phone ? null : (_) async => credential,
        ),
      ),
    );
    await waitFor(tester, find.text('连接主机'));
    if (phone) {
      await tapVisible(tester, find.byType(Switch));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, credential);
    }
    await tapVisible(tester, find.widgetWithText(FilledButton, '连接'));
    await waitFor(tester, find.textContaining('已同步'));
    await waitFor(tester, find.text('第一条演练会话'));
    if (phase == 'mac') {
      await send(tester, 'Mac 同步验证消息');
      await tapVisible(tester, find.text('创建演练审批'));
      await approvals(tester);
      await waitFor(tester, find.text('保存演练标记'));
      expect(find.text('待审批'), findsWidgets);
      // Reset the disposable QA layout so the test is repeatable even when a
      // previous QA run saved a different personal geometry. This never
      // touches the real application's preference domain.
      final menu = find.byKey(const ValueKey('axis-workspace-layout-menu'));
      await tapVisible(tester, menu);
      await tapVisible(tester, find.text('恢复默认布局'));
      await tester.pumpAndSettle();
      final left = find.byKey(const ValueKey('axis-projects-pane'));
      final right = find.byKey(const ValueKey('axis-approvals-pane'));
      final center = find.byKey(const ValueKey('axis-chat-pane'));
      final baselineLeft = tester.getSize(left).width;
      final baselineRight = tester.getSize(right).width;
      final baselineChat = tester.getSize(center).width;
      await capture(tester, captureKey, 'mac-workbench');
      await tester.drag(
        find.byKey(const ValueKey('axis-projects-divider')),
        const Offset(65, 0),
      );
      await tester.pumpAndSettle();
      await tester.drag(
        find.byKey(const ValueKey('axis-approvals-divider')),
        const Offset(-55, 0),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(left).width, greaterThan(baselineLeft + 30));
      expect(tester.getSize(right).width, greaterThan(baselineRight + 20));
      expect(tester.getSize(center).width, lessThan(baselineChat - 30));
      final resizedLeft = tester.getSize(left).width;
      final resizedRight = tester.getSize(right).width;
      final resizedChat = tester.getSize(center).width;
      await capture(tester, captureKey, 'mac-resized');
      await tapVisible(tester, menu);
      await tapVisible(tester, find.text('进入专注模式'));
      await tester.pumpAndSettle();
      expect(tester.getSize(center).width, greaterThan(resizedChat + 200));
      expect(find.textContaining('审批 (1)'), findsWidgets);
      await capture(tester, captureKey, 'mac-focus');
      await tapVisible(tester, menu);
      await tapVisible(tester, find.text('退出专注模式'));
      await tester.pumpAndSettle();
      expect(tester.getSize(left).width, closeTo(resizedLeft, 2));
      expect(tester.getSize(right).width, closeTo(resizedRight, 2));
      expect(find.text('待审批'), findsWidgets);
      debugPrint('QA_LAYOUT_VISIBLE_ASSERTIONS_PASS');
      await tapVisible(tester, find.byTooltip('设置 (⌘,)'));
      await waitFor(tester, find.byKey(const ValueKey('axis-preferences')));
      await capture(tester, captureKey, 'mac-settings');
      await tapVisible(tester, find.widgetWithText(FilledButton, '完成'));
    } else if (phone) {
      await waitFor(tester, find.text('Mac 同步验证消息'));
      await send(tester, 'iPhone 模拟器同步验证消息');
      await capture(tester, captureKey, 'ios-chat');
      await approvals(tester);
      await tapVisible(tester, find.widgetWithText(FilledButton, '批准'));
      await waitFor(tester, find.text('确认批准'));
      await tapVisible(tester, find.widgetWithText(FilledButton, '确认'));
      await waitFor(tester, find.text('已执行标记'));
      expect(find.text('执行次数: 1 · Rev 1'), findsOneWidget);
      await capture(tester, captureKey, 'ios-approval');
    } else if (phase == 'mac_verify') {
      await waitFor(tester, find.text('iPhone 模拟器同步验证消息'));
      await approvals(tester);
      await tester.pumpAndSettle();
      final left = find.byKey(const ValueKey('axis-projects-pane'));
      final right = find.byKey(const ValueKey('axis-approvals-pane'));
      for (var attempt = 0; attempt < 40; attempt++) {
        if (left.evaluate().isNotEmpty &&
            right.evaluate().isNotEmpty &&
            tester.getSize(left).width > 268 &&
            tester.getSize(right).width > 320) {
          break;
        }
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
      }
      expect(tester.getSize(left).width, greaterThan(268));
      expect(tester.getSize(right).width, greaterThan(320));
      debugPrint('QA_LAYOUT_NATIVE_PREFERENCES_REOPEN_PASS');
      await waitFor(tester, find.text('已执行标记'));
      expect(find.text('执行次数: 1 · Rev 1'), findsOneWidget);
    } else {
      fail('Unknown test phase');
    }
    expect(tester.takeException(), isNull);
    debugPrint('QA_VISIBLE_ASSERTIONS_PASS: $phase');
    // The platform integration runner terminates its test application.
    // Do not replace the native focus/accessibility tree with an empty widget.
  });
}
