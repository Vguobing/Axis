import 'package:axis_client/real_local_preview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

/// Native AX regression: synthetic in-memory messages only. No model or
/// listener, transport, credentials, files or production app route.
class _Fixture implements RealPreviewClient {
  int sends = 0;
  int reads = 0;
  String? id;
  bool complete = false;
  bool closed = false;
  @override
  Future<RealPreviewSnapshot> refresh() async {
    reads++;
    if (id == null) {
      return const RealPreviewSnapshot(messages: [], ready: true);
    }
    return RealPreviewSnapshot(
      messages: [
        const RealPreviewMessage('fixture-user', 'user', 'Synthetic question'),
        if (complete)
          RealPreviewMessage(
            'fixture-answer',
            'assistant',
            'Synthetic answer: no local model ran.',
            requestId: id,
            model: realLocalModelId,
          ),
      ],
      ready: false,
      busy: !complete,
      completed: complete,
    );
  }

  @override
  Future<void> submit(String requestId, String body) async {
    sends++;
    id = requestId;
  }

  @override
  Future<PreviewReceipt> receipt(String requestId, String body) async =>
      complete ? PreviewReceipt.committed : PreviewReceipt.pending;

  @override
  void close() {
    closed = true;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const enabled = bool.fromEnvironment('AXIS_REAL_PREVIEW_AX_FIXTURE');
  testWidgets(
    'native AX fixture retains stable composer and plain history',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final fixture = _Fixture();
        await tester.pumpWidget(RealLocalPreviewApp(client: fixture));
        await tester.pumpAndSettle();
        final composer = find.byKey(const ValueKey('real-preview-composer'));
        final send = find.byKey(const ValueKey('real-preview-send'));
        expect(find.text('本机已连接'), findsOneWidget);
        await tester.enterText(composer, 'Synthetic question');
        await tester.pump();
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(fixture.sends, 1);
        expect(find.text('正在等待本机模型'), findsOneWidget);
        expect(tester.widget<TextField>(composer).readOnly, false);
        expect(tester.widget<IconButton>(send).onPressed, isNull);
        fixture.complete = true;
        await tester.tap(find.byTooltip('重新读取记录'));
        await tester.pumpAndSettle();
        expect(find.text('本次测试已完成'), findsOneWidget);
        expect(
          find.text('Synthetic answer: no local model ran.'),
          findsOneWidget,
        );
        expect(find.byType(SelectableText), findsNothing);
        expect(tester.widget<TextField>(composer).readOnly, false);
        expect(tester.widget<IconButton>(send).onPressed, isNull);
        // Keep rendering/re-reading for a real wall-clock interval, with
        // semantics enabled throughout. This is not a screen reader test.
        final until = DateTime.now().add(const Duration(seconds: 65));
        while (DateTime.now().isBefore(until)) {
          await tester.pump(const Duration(milliseconds: 250));
          await Future<void>.delayed(const Duration(milliseconds: 250));
        }
        expect(fixture.sends, 1);
        expect(fixture.reads, greaterThan(2));
        expect(
          find.text('Synthetic answer: no local model ran.'),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox());
        expect(fixture.closed, true);
      } finally {
        semantics.dispose();
      }
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
