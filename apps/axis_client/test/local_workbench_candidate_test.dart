import 'dart:convert';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/local_workbench_candidate.dart';
import 'package:axis_client/main.dart';
import 'package:axis_client/outbox.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'outbox_integration_test.dart' show MemoryStore, DurableFake;

const oldDemoEcho =
    '本地演练回执：已将你的消息保存到主机。此回复由固定程序生成，没有调用 AI。你可以通过「创建演练审批」体验下一步，或切换到另一个设备观察同一会话。';

class CandidateFake extends DurableFake {
  CandidateFake(super.store) {
    msgs.clear();
  }
  int posts = 0, lookups = 0, credentialChecks = 0;
  String? active, body;
  bool completed = false, lost = false, forged = false;
  @override
  bool get localCandidateAvailable => true;
  @override
  Future<Json> health() async => {
    'protocol': 1,
    'mode': candidateHealthMode,
    'capabilities': [
      'workbench-v1',
      'host-proof-v1',
      'journal-proof-v1',
      'request-recovery-v1',
      candidateCapability,
    ],
  };
  @override
  Future<void> verifyAdminHost(String token, Json health) async {
    credentialChecks++;
  }

  @override
  Future<Json> candidateState(String? session) async {
    final snapshot = await super.stateFor(session);
    final wb = snapshot['workbench'] as Json;
    return {
      ...snapshot,
      'workbench': {
        ...wb,
        'mode': 'real-local-candidate',
        'modelCalls': active == null
            ? 0
            : completed
            ? 1
            : null,
        'localCandidate': {
          'state': active == null
              ? 'ready'
              : completed
              ? 'completed'
              : 'pending',
          'canSend': active == null || completed,
          'modelId': candidateModel,
          'modelDigest': candidateDigest,
          'projectId': 'axis-demo',
          'sessionId': 'session1',
          'activeRequestId': completed ? null : active,
          'provenance': completed
              ? [
                  {
                    'messageId': 'reply1',
                    'requestId': active,
                    'modelId': candidateModel,
                    'modelDigest': candidateDigest,
                    'outputDigest': forged
                        ? '0' * 64
                        : sha256.convert(utf8.encode(oldDemoEcho)).toString(),
                    'generatedTokens': 2,
                    'doneReason': 'stop',
                    'source': 'local_ollama',
                  },
                ]
              : [],
        },
      },
    };
  }

  @override
  Future<CandidateReceipt> candidateSubmit(
    String session,
    String value,
    String key,
  ) async {
    expect(store.records[key]?.digest, outboxPayloadDigest(value));
    posts++;
    active = key;
    body = value;
    msgs.add({
      'id': 'user1',
      'role': 'user',
      'body': value,
      'sessionId': session,
      'seq': 1,
      'createdAt': 1,
      'actionId': null,
    });
    if (lost) throw StateError('fixture response lost');
    return CandidateReceipt.parse(
      {
        'state': 'pending',
        'sessionId': session,
        'messageId': 'user1',
        'requestId': key,
      },
      session,
      key,
      submitted: true,
    );
  }

  void complete() {
    completed = true;
    msgs.add({
      'id': 'reply1',
      'role': 'assistant',
      'body': oldDemoEcho,
      'sessionId': 'session1',
      'seq': 2,
      'createdAt': 1,
      'actionId': null,
    });
  }

  @override
  Future<CandidateReceipt> candidateLookup(
    String session,
    String key,
    String digest,
  ) async {
    lookups++;
    if (active != key) {
      return CandidateReceipt.parse({'state': 'not_recorded'}, session, key);
    }
    expect(digest, outboxPayloadDigest(body!));
    return CandidateReceipt.parse(
      completed
          ? {
              'state': 'committed',
              'result': {
                'sessionId': session,
                'messageId': 'user1',
                'replyId': 'reply1',
                'requestId': key,
                'replayed': true,
              },
            }
          : {
              'state': 'pending',
              'sessionId': session,
              'messageId': 'user1',
              'requestId': key,
            },
      session,
      key,
    );
  }
}

class _ResidualStore extends MemoryStore {
  @override
  Future<void> put(OutboxEntry entry) async {
    await super.put(entry);
    throw StateError('fixture durable write response lost');
  }
}

Future<void> openCandidate(
  WidgetTester tester,
  CandidateFake fake, {
  bool allow = true,
}) async {
  tester.view.physicalSize = const Size(1250, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    AxisApp(
      apiFactory: (_) => fake,
      outboxStore: fake.store,
      useNativeCredential: true,
      credentialProvider: (_) async => 'synthetic-token',
      requireManagedHostProof: true,
      autoLaunchLocalHost: false,
      allowLocalWorkbenchCandidate: allow,
    ),
  );
  await tester.ensureVisible(find.widgetWithText(FilledButton, '连接'));
  await tester.tap(find.widgetWithText(FilledButton, '连接'));
  await tester.pumpAndSettle();
}

void main() {
  test('strict candidate state rejects forged reply digest', () async {
    final f = CandidateFake(MemoryStore());
    f.active = 'a' * 48;
    f.body = 'fixture prompt';
    f.msgs.add({
      'id': 'user1',
      'role': 'user',
      'body': f.body,
      'sessionId': 'session1',
      'seq': 1,
      'createdAt': 1,
      'actionId': null,
    });
    f.complete();
    expect(
      CandidateWorkbenchState.parse(await f.candidateState(null)).canSend,
      true,
    );
    final malformed = await f.candidateState(null);
    (malformed['workbench'] as Json)['modelCalls'] = 0;
    expect(
      () => CandidateWorkbenchState.parse(malformed),
      throwsFormatException,
    );
    final nonInteger = await f.candidateState(null);
    (nonInteger['workbench'] as Json)['modelCalls'] = 1.0;
    expect(
      () => CandidateWorkbenchState.parse(nonInteger),
      throwsFormatException,
    );
    final order = await f.candidateState(null);
    final entries = (order['workbench'] as Json)['messages'] as List;
    entries[1] = {...entries[1] as Json, 'seq': 1};
    expect(() => CandidateWorkbenchState.parse(order), throwsFormatException);
    final two = await f.candidateState(null);
    final twoWb = two['workbench'] as Json;
    final twoLocal = twoWb['localCandidate'] as Json;
    final twoMessages = List<Json>.of((twoWb['messages'] as List).cast<Json>());
    twoMessages.addAll([
      {...twoMessages.first, 'id': 'user2', 'seq': 3},
      {...twoMessages.last, 'id': 'reply2', 'seq': 4},
    ]);
    twoWb['messages'] = twoMessages;
    twoWb['modelCalls'] = 2;
    twoLocal['provenance'] = [
      ...(twoLocal['provenance'] as List),
      {
        ...(twoLocal['provenance'] as List).first as Json,
        'messageId': 'reply2',
        'requestId': 'b' * 48,
      },
    ];
    final validTwo = CandidateWorkbenchState.parse(two);
    final crossed = CandidateReceipt.parse(
      {
        'state': 'committed',
        'result': {
          'sessionId': 'session1',
          'messageId': 'user1',
          'replyId': 'reply2',
          'requestId': 'b' * 48,
          'replayed': true,
        },
      },
      'session1',
      'b' * 48,
    );
    expect(
      validTwo.confirms(
        crossed,
        'b' * 48,
        outboxPayloadDigest('fixture prompt'),
      ),
      false,
    );
    f.forged = true;
    final forged = await f.candidateState(null);
    expect(() => CandidateWorkbenchState.parse(forged), throwsFormatException);
  });
  testWidgets(
    'normal app rejects candidate by default before credential proof',
    (tester) async {
      final f = CandidateFake(MemoryStore());
      await openCandidate(tester, f, allow: false);
      expect(f.credentialChecks, 0);
      expect(f.posts, 0);
      expect(find.byKey(const ValueKey('composer')), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'ordinary candidate composer submits once, verifies readback, and never retries unknown',
    (tester) async {
      final f = CandidateFake(MemoryStore())..lost = true;
      await openCandidate(tester, f);
      final composer = find.byKey(const ValueKey('composer')),
          send = find.byKey(const ValueKey('send'));
      expect(composer, findsOneWidget);
      await tester.enterText(composer, 'fixture prompt');
      await tester.pump();
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(f.posts, 1);
      expect(f.store.records.length, 1);
      expect(tester.widget<TextField>(composer).readOnly, false);
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      await tester.enterText(composer, 'replacement');
      await tester.pump();
      expect(
        tester.widget<TextField>(composer).controller!.text,
        'fixture prompt',
      );
      f.complete();
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text(oldDemoEcho), findsOneWidget);
      expect(find.text('Qwen · 本机生成'), findsOneWidget);
      expect(find.text('消息已保存到主机。'), findsNothing);
      expect(f.store.records, isEmpty);
      expect(f.posts, 1);
      expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
      await tester.enterText(composer, 'next question');
      await tester.pump();
      expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'restored not_recorded candidate intent is read-only and blocks new key',
    (tester) async {
      final store = MemoryStore(), f = CandidateFake(store);
      final entry = OutboxEntry(
        scope: OutboxScope(
          runtimeId: f.verifiedRuntimeId!,
          journalId: f.verifiedJournalId!,
        ),
        kind: OutboxKind.message,
        target: 'session1',
        digest: outboxPayloadDigest('old body'),
        requestId: 'a' * 48,
        createdAt: 1,
      );
      store.records[entry.requestId] = entry;
      await openCandidate(tester, f);
      final composer = find.byKey(const ValueKey('composer')),
          send = find.byKey(const ValueKey('send'));
      await tester.enterText(composer, 'new body');
      await tester.pump();
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(ValueKey('outbox-retry-${entry.requestId}')),
            )
            .onPressed,
        isNull,
      );
      expect(f.lookups, greaterThan(0));
      expect(f.posts, 0);
      expect(store.records[entry.requestId], entry);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('definite pre-dispatch storage failure releases editable draft', (
    tester,
  ) async {
    final f = CandidateFake(MemoryStore());
    await openCandidate(tester, f);
    f.store.failPut = true;
    final composer = find.byKey(const ValueKey('composer')),
        send = find.byKey(const ValueKey('send'));
    await tester.enterText(composer, 'original draft');
    await tester.pump();
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(f.posts, 0);
    expect(f.store.records, isEmpty);
    await tester.enterText(composer, 'edited draft');
    await tester.pump();
    expect(tester.widget<TextField>(composer).controller!.text, 'edited draft');
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('pre-dispatch durable residual stays locked, never posts', (
    tester,
  ) async {
    final f = CandidateFake(_ResidualStore());
    await openCandidate(tester, f);
    final composer = find.byKey(const ValueKey('composer')),
        send = find.byKey(const ValueKey('send'));
    await tester.enterText(composer, 'original draft');
    await tester.pump();
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(f.posts, 0);
    expect(f.store.records.length, 1);
    expect(tester.widget<FilledButton>(send).onPressed, isNull);
    await tester.enterText(composer, 'edited draft');
    await tester.pump();
    expect(
      tester.widget<TextField>(composer).controller!.text,
      'original draft',
    );
    await tester.pumpWidget(const SizedBox());
  });
}
