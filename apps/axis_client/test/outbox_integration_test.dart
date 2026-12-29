import 'package:axis_client/axis_api.dart';
import 'package:axis_client/main.dart';
import 'package:axis_client/outbox.dart';
import 'package:axis_client/outbox_recovery_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'workbench_test.dart' show WorkbenchFake;

// Persists across the two widget lifetimes, exactly as a native private store
// would. No real app container, host credential or user data is touched.
class MemoryStore implements OutboxStore {
  final Map<String, OutboxEntry> records = {};
  bool failPut = false;
  int writes = 0, removals = 0;
  @override
  Future<List<OutboxEntry>> list() async => records.values.toList();
  @override
  Future<void> put(OutboxEntry entry) async {
    writes++;
    if (failPut) throw StateError('Synthetic storage unavailable');
    if (records.containsKey(entry.requestId) &&
        records[entry.requestId] != entry) {
      throw StateError('Metadata conflict');
    }
    records[entry.requestId] = entry;
  }

  @override
  Future<void> remove(OutboxEntry entry) async {
    if (records.containsKey(entry.requestId) &&
        records[entry.requestId] != entry) {
      throw StateError('Wrong binding');
    }
    removals++;
    records.remove(entry.requestId);
  }
}

class DurableFake extends WorkbenchFake {
  DurableFake(this.store) : super('http://127.0.0.1:8788');
  final MemoryStore store;
  final Map<String, Json> receipts = {};
  final Map<String, Json> decisions = {};
  final List<String> lookedUp = [];
  String journal = 'a' * 64;
  String failure = '';
  bool staleDecision = false, failDecisionLookup = false;
  int decisionCalls = 0;
  @override
  String? get verifiedRuntimeId => '1' * 64;
  @override
  String? get verifiedJournalId => journal;
  @override
  Future<Json> health() async => {
    'protocol': 1,
    'mode': 'local-demo-marker',
    'capabilities': [
      'workbench-v1',
      'host-proof-v1',
      'journal-proof-v1',
      'request-recovery-v1',
    ],
  };
  @override
  Future<void> verifyAdminHost(String credential, Json health) async {}
  @override
  Future<Json> stateFor(String? id) async {
    final snapshot = await super.stateFor(id);
    final result = {
      ...snapshot,
      'device': {'id': 'host-admin', 'name': 'QA', 'role': 'admin'},
    };
    if (!staleDecision) return result;
    final stale = cards
        .map((a) => {...a, 'status': 'pending', 'effectCount': 0})
        .toList();
    return {
      ...result,
      'actions': stale,
      'workbench': {...result['workbench'] as Json, 'actions': stale},
    };
  }

  @override
  Future<Json?> workspaceReceipt(
    String kind,
    String target,
    String payload,
    String requestId,
  ) => workspaceReceiptDigest(
    kind,
    target,
    outboxPayloadDigest(payload),
    requestId,
  );
  @override
  Future<Json?> workspaceReceiptDigest(
    String kind,
    String target,
    String digest,
    String requestId,
  ) async {
    lookedUp.add(requestId);
    final entry = store.records[requestId];
    if (entry == null || entry.scope.journalId != journal) {
      throw StateError('wrong scope or missing durable binding');
    }
    if (entry.digest != digest ||
        entry.target != target ||
        entry.kind.wireName != kind) {
      throw StateError('wrong binding');
    }
    return receipts[requestId];
  }

  @override
  Future<Json> sendMessage(String sid, String body, String key) async {
    final entry = store.records[key];
    if (entry == null ||
        entry.digest != outboxPayloadDigest(body) ||
        entry.scope.journalId != journal) {
      throw StateError('send occurred before durable write');
    }
    final mode = failure;
    failure = '';
    if (mode == 'absent') {
      requestKeys.add(key);
      throw const AxisApiError(500, 'internal', 'Not confirmed');
    }
    final result = await super.sendMessage(sid, body, key);
    receipts[key] = result;
    if (mode == 'lost') throw const AxisApiError(500, 'internal', 'Reply lost');
    return result;
  }

  @override
  Future<Json?> decisionReceipt(Json action, String choice, String key) async {
    lookedUp.add(key);
    final entry = store.records[key];
    if (entry == null) return null;
    if (entry.scope.journalId != journal ||
        entry.target != action['id'] ||
        entry.choice != choice) {
      throw StateError('decision binding mismatch');
    }
    if (failDecisionLookup) {
      throw const AxisApiError(500, 'internal', 'Lookup unavailable');
    }
    return decisions[key];
  }

  @override
  Future<Json> decide(Json action, String choice, String key) async {
    final entry = store.records[key];
    if (entry == null ||
        entry.kind != OutboxKind.decision ||
        entry.choice != choice) {
      throw StateError('decision sent before durable write');
    }
    decisionCalls++;
    final result = await super.decide(action, choice, key);
    decisions[key] = result;
    throw const AxisApiError(500, 'internal', 'Decision reply lost');
  }
}

final composer = find.byKey(const ValueKey('composer'));
final send = find.byKey(const ValueKey('send'));
Future<void> open(
  WidgetTester tester,
  DurableFake fake, {
  Size size = const Size(1250, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  await tester.pumpWidget(
    AxisApp(
      apiFactory: (_) => fake,
      outboxStore: fake.store,
      requireManagedHostProof: true,
      autoLaunchLocalHost: false,
      useNativeCredential: false,
    ),
  );
  await tester.enterText(find.byType(TextField).at(1), 'synthetic-token');
  await tester.ensureVisible(find.widgetWithText(FilledButton, '连接'));
  await tester.tap(find.widgetWithText(FilledButton, '连接'));
  await tester.pumpAndSettle();
}

Future<void> close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

Future<void> submit(WidgetTester tester, String body) async {
  await tester.enterText(composer, body);
  await tester.pump();
  await tester.tap(send);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {});
  testWidgets('fails closed before network mutation when durable write fails', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = MemoryStore(), fake = DurableFake(store);
    await open(tester, fake);
    store.failPut = true;
    await submit(tester, 'do not send');
    expect(fake.requestKeys, isEmpty);
    expect(fake.lookedUp, isEmpty);
    expect(store.writes, 1);
    expect(tester.widget<TextField>(composer).controller!.text, 'do not send');
    expect(find.byKey(const ValueKey('outbox-refresh')), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.byKey(const ValueKey('outbox-refresh')))
          .onPressed,
      isNotNull,
    );
    await close(tester);
  });
  testWidgets(
    'restart resolves committed receipt without resending or retaining message text',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryStore(), fake = DurableFake(store);
      await open(tester, fake);
      fake.failure = 'lost';
      await submit(tester, '私密合成消息');
      expect(store.records.length, 1);
      expect(fake.requestKeys.length, 1);
      final original = store.records.values.single;
      expect(original.encode(), isNot(contains('私密合成消息')));
      expect(fake.msgs.length, 3);
      await close(tester);
      await open(tester, fake);
      expect(store.records, isEmpty);
      expect(fake.requestKeys, [original.requestId]);
      expect(fake.msgs.length, 3);
      expect(fake.lookedUp.where((key) => key == original.requestId).length, 2);
      await close(tester);
    },
  );
  testWidgets(
    'restart missing receipt stays blocked, explicit exact original input reuses key',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryStore(), fake = DurableFake(store);
      await open(tester, fake);
      fake.failure = 'absent';
      await submit(tester, '第一次未确认');
      final original = store.records.values.single;
      await close(tester);
      await open(tester, fake);
      expect(fake.requestKeys, [original.requestId]);
      expect(store.records.length, 1);
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      final retry = find.byKey(ValueKey('outbox-retry-${original.requestId}'));
      final scroll = find
          .descendant(
            of: find.byType(OutboxRecoveryPanel),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(retry, 90, scrollable: scroll);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      final entry = find.descendant(
        of: dialog,
        matching: find.byType(TextField),
      );
      await tester.enterText(entry, '第一次未确认');
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认重试原请求'));
      await tester.pumpAndSettle();
      expect(fake.requestKeys, [original.requestId, original.requestId]);
      expect(store.records, isEmpty);
      expect(fake.msgs.length, 3);
      await close(tester);
    },
  );
  testWidgets('new journal cannot look up or retry previous journal entry', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = MemoryStore(), fake = DurableFake(store);
    await open(tester, fake);
    fake.failure = 'absent';
    await submit(tester, '原主机');
    final saved = store.records.values.single;
    final lookups = fake.lookedUp.length;
    await close(tester);
    fake.journal = 'b' * 64;
    await open(tester, fake);
    expect(fake.lookedUp.length, lookups);
    expect(store.records[saved.requestId], saved);
    expect(find.text('核对并重试'), findsNothing);
    expect(fake.requestKeys, [saved.requestId]);
    await close(tester);
  });
  testWidgets(
    'restored confirmed decision with stale card blocks opposite until terminal snapshot',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryStore(), fake = DurableFake(store);
      await fake.requestDemoApproval('session1', 'synthetic-initial-card');
      await open(tester, fake);
      await tester.tap(find.widgetWithText(FilledButton, '批准'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '确认'));
      await tester.pumpAndSettle();
      expect(store.records.length, 1);
      expect(fake.decisionCalls, 1);
      fake.staleDecision = true;
      await close(tester);
      await open(tester, fake);
      expect(store.records.length, 1);
      expect(fake.decisionCalls, 1);
      final reject = find.widgetWithText(OutlinedButton, '拒绝');
      expect(reject, findsNothing);
      expect(find.text('核对并重试'), findsOneWidget);
      fake.staleDecision = false;
      await tester.tap(find.byTooltip('刷新主机'));
      await tester.pumpAndSettle();
      expect(store.records, isEmpty);
      expect(fake.decisionCalls, 1);
      expect(fake.cards.single['effectCount'], 1);
      await close(tester);
    },
  );
  testWidgets(
    'terminal card stays pending until original receipt is reconciled',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryStore(), fake = DurableFake(store);
      await fake.requestDemoApproval('session1', 'synthetic-initial-card');
      await open(tester, fake);
      await tester.tap(find.widgetWithText(FilledButton, '批准'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '确认'));
      await tester.pumpAndSettle();
      expect(store.records.length, 1);
      expect(fake.decisionCalls, 1);
      fake.failDecisionLookup = true;
      await tester.tap(find.byTooltip('刷新主机'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('inspector-pending')));
      await tester.pumpAndSettle();
      expect(find.text('主机已记录终态，原决定待核实，请同步。'), findsOneWidget);
      expect(find.text('待处理 (1)'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '批准'), findsNothing);
      expect(find.widgetWithText(OutlinedButton, '拒绝'), findsNothing);
      expect(store.records.length, 1);
      fake.failDecisionLookup = false;
      await tester.tap(find.byTooltip('刷新主机'));
      await tester.pumpAndSettle();
      expect(store.records, isEmpty);
      expect(find.text('待处理 (0)'), findsOneWidget);
      expect(fake.decisionCalls, 1);
      await close(tester);
    },
  );
  testWidgets('small phone recovery input remains reachable with keyboard', (
    tester,
  ) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetViewInsets);
    final store = MemoryStore(), fake = DurableFake(store);
    final original = OutboxEntry(
      scope: OutboxScope(
        runtimeId: fake.verifiedRuntimeId!,
        journalId: fake.verifiedJournalId!,
      ),
      kind: OutboxKind.message,
      target: 'session1',
      digest: outboxPayloadDigest('mobile original'),
      requestId: 'a' * 48,
      createdAt: 1,
    );
    store.records[original.requestId] = original;
    await open(tester, fake, size: const Size(390, 844));
    final retry = find.byKey(ValueKey('outbox-retry-${original.requestId}'));
    final scroll = find
        .descendant(
          of: find.byType(OutboxRecoveryPanel),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(retry, 90, scrollable: scroll);
    await tester.pumpAndSettle();
    await tester.tap(retry);
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 420);
    await tester.pumpAndSettle();
    final dialog = find.byType(AlertDialog),
        field = find.descendant(of: dialog, matching: find.byType(TextField));
    await tester.enterText(field, 'mobile original');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('确认重试原请求'), findsOneWidget);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认重试原请求'));
    await tester.pumpAndSettle();
    expect(fake.requestKeys, [original.requestId]);
    expect(store.records, isEmpty);
    await close(tester);
  });
}
