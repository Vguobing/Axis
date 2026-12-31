import 'dart:io';

import 'package:axis_client/real_local_preview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

/// Runs only by explicit invocation with disposable private launcher scope.
/// Never use this integration test with production data or an ordinary host.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('AXIS_REAL_PREVIEW_E2E');
  testWidgets(
    'private actual one-shot model UI read-back',
    (tester) async {
      final scope = RealPreviewScope(
        origin: const String.fromEnvironment('AXIS_REAL_PREVIEW_ORIGIN'),
        token: const String.fromEnvironment('AXIS_REAL_PREVIEW_TOKEN'),
        journalId: const String.fromEnvironment('AXIS_REAL_PREVIEW_JOURNAL_ID'),
        instanceId: const String.fromEnvironment(
          'AXIS_REAL_PREVIEW_INSTANCE_ID',
        ),
        sessionId: const String.fromEnvironment('AXIS_REAL_PREVIEW_SESSION_ID'),
        projectId: const String.fromEnvironment('AXIS_REAL_PREVIEW_PROJECT_ID'),
      );
      expect(Platform.isMacOS, true);
      await tester.pumpWidget(
        RealLocalPreviewApp(client: LoopbackRealPreviewClient(scope)),
      );
      Future<void> waitFor(Finder finder, Duration timeout) async {
        final until = DateTime.now().add(timeout);
        while (finder.evaluate().isEmpty && DateTime.now().isBefore(until)) {
          await tester.pump(const Duration(milliseconds: 200));
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        expect(finder, findsOneWidget);
      }

      await waitFor(find.text('本机已连接'), const Duration(seconds: 25));
      const prompt = '用一句话解释什么是版本控制。';
      await tester.enterText(
        find.byKey(const ValueKey('real-preview-composer')),
        prompt,
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('real-preview-send')));
      await tester.pump();
      await waitFor(find.text('本次测试已完成'), const Duration(seconds: 120));
      expect(find.text('Qwen · 本机生成'), findsOneWidget);
      expect(find.text(prompt), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('real-preview-send')))
            .onPressed,
        isNull,
      );
      await tester.tap(find.byTooltip('重新读取记录'));
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Qwen · 本机生成'), findsOneWidget);
      expect(find.text(prompt), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
