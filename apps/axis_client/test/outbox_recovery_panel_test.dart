import 'package:axis_client/outbox.dart';
import 'package:axis_client/outbox_recovery_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final scope = OutboxScope(runtimeId: 'a' * 64, journalId: 'b' * 64);
const content = '原来输入的一条消息';
const originalTarget = 'session-0123456789-very-long-original-target';
OutboxEntry workspace({OutboxKind kind = OutboxKind.message, String? digest}) =>
    OutboxEntry(
      scope: scope,
      kind: kind,
      target: originalTarget,
      digest: digest ?? outboxPayloadDigest(content),
      requestId: 'c' * 48,
      createdAt: 1234,
    );
OutboxEntry decision() => OutboxEntry(
  scope: scope,
  kind: OutboxKind.decision,
  target: 'action-12345-abcdef',
  digest: 'd' * 64,
  requestId: 'e' * 48,
  createdAt: 2345,
  revision: 2,
  choice: 'reject',
);

Widget panel({
  required List<OutboxEntry> entries,
  required OutboxRetry onRetry,
  required Set<String> ids,
  VoidCallback? onRefresh,
  OutboxScope? verifiedScope,
  bool english = false,
}) => MaterialApp(
  home: Scaffold(
    body: OutboxRecoveryPanel(
      entries: entries,
      scope: verifiedScope ?? scope,
      retryableRequestIds: ids,
      english: english,
      busy: false,
      onRefresh: onRefresh ?? () {},
      onRetry: onRetry,
    ),
  ),
);

Finder retryButton(OutboxEntry entry) =>
    find.byKey(ValueKey('outbox-retry-${entry.requestId}'));
final confirmButton = find.byKey(const ValueKey('outbox-confirm-retry'));

void main() {
  testWidgets('explicit matching original text only; refresh never resends', (
    tester,
  ) async {
    final entry = workspace();
    final retried = <({OutboxEntry entry, String? payload})>[];
    var refreshed = 0;
    await tester.pumpWidget(
      panel(
        entries: [entry],
        ids: {entry.requestId},
        onRefresh: () => refreshed++,
        onRetry: (entry, payload) async =>
            retried.add((entry: entry, payload: payload)),
      ),
    );
    await tester.pumpAndSettle();
    expect(retried, isEmpty);
    expect(find.textContaining(content), findsNothing);
    expect(find.textContaining(entry.target), findsNothing);
    expect(find.textContaining(entry.requestId), findsNothing);
    expect(find.textContaining(entry.digest), findsNothing);
    expect(find.text('待确认原请求'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('outbox-refresh')));
    await tester.pump();
    expect(refreshed, 1);
    expect(retried, isEmpty);
    await tester.ensureVisible(retryButton(entry));
    await tester.tap(retryButton(entry));
    await tester.pumpAndSettle();
    final original = find.byKey(const ValueKey('outbox-original-input'));
    expect(tester.widget<FilledButton>(confirmButton).onPressed, isNull);
    await tester.enterText(original, '不匹配');
    await tester.pumpAndSettle();
    expect(find.text('与原请求摘要不一致'), findsOneWidget);
    expect(tester.widget<FilledButton>(confirmButton).onPressed, isNull);
    expect(retried, isEmpty);
    await tester.enterText(original, '  $content  ');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(confirmButton).onPressed, isNotNull);
    await tester.tap(confirmButton);
    await tester.pumpAndSettle();
    expect(retried, [(entry: entry, payload: content)]);
  });

  testWidgets(
    'decision shows original choice and requires explicit confirmation, sends no text',
    (tester) async {
      final entry = decision();
      final payloads = <String?>[];
      await tester.pumpWidget(
        panel(
          entries: [entry],
          ids: {entry.requestId},
          english: true,
          onRetry: (candidate, payload) async {
            expect(candidate, entry);
            payloads.add(payload);
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('original choice: Reject'), findsOneWidget);
      await tester.tap(retryButton(entry));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('outbox-original-input')), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(payloads, isEmpty);
      await tester.tap(retryButton(entry));
      await tester.pumpAndSettle();
      await tester.tap(confirmButton);
      await tester.pumpAndSettle();
      expect(payloads, [null]);
    },
  );

  testWidgets(
    'unverified scope and inconsistent fixed payload cannot trigger retry',
    (tester) async {
      final entry = workspace(kind: OutboxKind.demoApproval, digest: 'f' * 64);
      final valid = workspace();
      var count = 0;
      await tester.pumpWidget(
        panel(
          entries: [entry],
          ids: {entry.requestId},
          onRetry: (_, _) async => count++,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<OutlinedButton>(retryButton(entry)).onPressed,
        isNull,
      );
      await tester.pumpWidget(
        panel(
          entries: [valid],
          ids: {valid.requestId},
          verifiedScope: OutboxScope(runtimeId: 'a' * 64, journalId: 'f' * 64),
          onRetry: (_, _) async => count++,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<OutlinedButton>(retryButton(valid)).onPressed,
        isNull,
      );
      expect(count, 0);
    },
  );

  testWidgets(
    'fresh state change while confirmation is open disables stale retry',
    (tester) async {
      final entry = workspace();
      var count = 0;
      final ids = ValueNotifier<Set<String>>({entry.requestId});
      addTearDown(ids.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<Set<String>>(
              valueListenable: ids,
              builder: (_, current, _) => OutboxRecoveryPanel(
                entries: [entry],
                english: false,
                busy: false,
                scope: scope,
                retryableRequestIds: current,
                onRefresh: () {},
                onRetry: (_, _) async => count++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(retryButton(entry));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('outbox-original-input')),
        content,
      );
      await tester.pumpAndSettle();
      ids.value = {}; // e.g. a refreshed lookup detected conflict.
      await tester.pumpAndSettle();
      await tester.tap(confirmButton);
      await tester.pumpAndSettle();
      expect(count, 0);
      expect(
        tester.widget<OutlinedButton>(retryButton(entry)).onPressed,
        isNull,
      );
    },
  );
}
