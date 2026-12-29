import 'dart:async';
import 'dart:convert';

import 'package:axis_client/remote_outbox.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'remote_session_test.dart' as f;

final scope = RemoteOutboxScope(f.scope, f.actor);
final original = 'a' * 48;
final other = 'b' * 48;
final fixtureDigest = 'c' * 64;
const body = 'Synthetic message';

RemoteOutboxEntry sample({
  RemoteOutboxScope? binding,
  RemoteOutboxKind kind = RemoteOutboxKind.message,
  String? requestId,
}) => RemoteOutboxEntry(
  scope: binding ?? scope,
  kind: kind,
  target: kind == RemoteOutboxKind.message ? 'session-one' : 'action-one',
  digest: kind == RemoteOutboxKind.message
      ? remoteMessageDigest(body)
      : fixtureDigest,
  requestId: requestId ?? original,
  createdAt: f.clock,
  revision: kind == RemoteOutboxKind.decision ? 1 : null,
  choice: kind == RemoteOutboxKind.decision ? 'reject' : null,
);

final class Store implements RemoteOutboxStore {
  final entries = <RemoteOutboxEntry>[];
  bool failPut = false, failRemove = false, failList = false;
  Completer<void>? delayedPut;
  int puts = 0, removes = 0;
  @override
  Future<List<RemoteOutboxEntry>> list(RemoteOutboxScope scope) async {
    if (failList) throw const RemoteOutboxException('outbox_storage');
    return List.of(entries);
  }

  @override
  Future<void> put(RemoteOutboxEntry e) async {
    puts++;
    if (failPut) throw const RemoteOutboxException('outbox_storage');
    if (!entries.contains(e)) entries.add(e);
    if (delayedPut != null) await delayedPut!.future;
  }

  @override
  Future<void> remove(RemoteOutboxEntry e) async {
    removes++;
    if (failRemove) throw const RemoteOutboxException('outbox_storage');
    if (!entries.remove(e)) {
      throw const RemoteOutboxException('outbox_conflict');
    }
  }
}

Future<RemoteDurableSession> durable(f.FakeWire wire, Store store) async =>
    RemoteDurableSession(
      session: await f.verified(wire),
      store: store,
      now: () => f.clock,
    );
Matcher denied(String code) =>
    throwsA(isA<RemoteOutboxException>().having((e) => e.code, 'code', code));
List<f.WireCall> mutations(f.FakeWire w) => w.calls
    .where((c) => c.path == f.messagePath || c.path == f.decisionPath)
    .toList();
Map<String, dynamic> decisionReceipt() => {
  'id': 'action-one',
  'sessionId': 'session-one',
  'kind': 'demo_marker',
  'title': 'A',
  'description': 'Harmless synthetic marker',
  'revision': 1,
  'digest': fixtureDigest,
  'status': 'rejected',
  'createdAt': f.clock,
  'decidedAt': f.clock,
  'decidedBy': f.actor,
  'effectCount': 0,
  'replayed': false,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('JS normalization and digest match independently computed Node SHA256 fixtures', () {
    for (final (input, hash) in [
      (
        '\u00a0中文🙂\n\t引号"/  \ufeff',
        '5cccdf5eba55e81dcd0b37105449d574cdbd1467bbf1a6d8be088cd8b5c8ed29',
      ),
      (
        '\u0085abc\u0085',
        '5f015870cc2fc41b4849085e1657a8e7014c70f54225ed86c94a601a94ab5332',
      ),
      (
        'a\u2028b\u2029c',
        '18c6bee2c10cadf5dec772e4b216f9060a21814a302ce989e183178afcf43e1a',
      ),
    ]) {
      expect(remoteMessageDigest(normalizeRemoteMessage(input)), hash);
    }
    expect(
      () => normalizeRemoteMessage(String.fromCharCode(0xd800)),
      denied('outbox_invalid'),
    );
    expect(() => normalizeRemoteMessage('x\u0000'), denied('outbox_invalid'));
  });
  test('exact metadata rejects leaked body/token, wrong role/actor and noncanonical binding', () {
    final e = sample();
    final valid = e.toJson();
    expect(RemoteOutboxEntry.fromJson(valid), e);
    expect(valid.keys, isNot(contains('body')));
    expect(valid.keys, isNot(contains('token')));
    for (final change in [
      {'token': f.token},
      {'body': body},
      {'actorId': 'host-admin'},
      {'kind': 'project'},
      {'version': true},
      {'createdAt': 1.0},
      {'requestId': 'A' * 48},
      {'endpoint': 'https://127.0.0.1:8789'},
      {'revision': 1},
      {'choice': 'reject'},
    ]) {
      expect(
        () => RemoteOutboxEntry.fromJson({...valid, ...change}),
        denied('outbox_invalid'),
      );
    }
    expect(
      RemoteOutboxEntry.fromJson(
        sample(kind: RemoteOutboxKind.decision).toJson(),
      ),
      sample(kind: RemoteOutboxKind.decision),
    );
  });
  test(
    'native storage exact typed map shape and safe error codes, no secret data',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const ch = MethodChannel('axis/test-only-outbox');
      final calls = <MethodCall>[];
      final e = sample();
      Object? reply;
      messenger.setMockMethodCallHandler(ch, (call) async {
        calls.add(call);
        return reply;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(ch, null));
      final s = NativeRemoteOutboxStore(ch);
      reply = [e.toJson()];
      expect(await s.list(scope), [e]);
      expect(calls.last.arguments, {'scope': scope.toJson()});
      reply = null;
      await s.put(e);
      await s.remove(e);
      expect(
        calls
            .where((c) => c.method != 'list')
            .every(
              (c) =>
                  jsonEncode(c.arguments) == jsonEncode({'entry': e.toJson()}),
            ),
        isTrue,
      );
      reply = [e.toJson(), e.toJson()];
      await expectLater(s.list(scope), denied('outbox_conflict'));
      reply = [
        {...e.toJson(), 'actorId': f.otherActor},
      ];
      await expectLater(s.list(scope), denied('outbox_conflict'));
      reply = true;
      await expectLater(s.put(e), denied('outbox_storage'));
      messenger.setMockMethodCallHandler(
        ch,
        (_) async =>
            throw PlatformException(code: 'synthetic-secret', message: f.token),
      );
      await expectLater(s.list(scope), denied('outbox_storage'));
    },
  );
  test(
    'cannot submit before verified actor, storage failure means zero mutation',
    () async {
      final wire = f.FakeWire();
      final s = await f.opened(wire);
      final store = Store();
      final c = RemoteDurableSession(session: s, store: store);
      await expectLater(
        c.sendMessage(target: 'session-one', requestId: original, text: body),
        denied('actor_unverified'),
      );
      expect(store.puts, 0);
      await s.restore(actorId: f.actor, token: f.token);
      store.failPut = true;
      await expectLater(
        c.sendMessage(target: 'session-one', requestId: original, text: body),
        denied('outbox_storage'),
      );
      expect(mutations(wire), isEmpty);
    },
  );
  test(
    'mutation awaits durable write, then exact receipt cleans only original',
    () async {
      final wire = f.FakeWire();
      final store = Store()..delayedPut = Completer<void>();
      final c = await durable(wire, store);
      final pending = c.sendMessage(
        target: 'session-one',
        requestId: original,
        text: '  $body  ',
      );
      await f.until(() => store.puts == 1);
      expect(mutations(wire), isEmpty);
      await expectLater(
        c.sendMessage(target: 'session-one', requestId: other, text: 'Another'),
        denied('busy'),
      );
      expect(store.entries.single, sample());
      store.delayedPut!.complete();
      final result = await pending;
      expect(result.status, RemoteDurableStatus.committed);
      expect(result.pendingMetadata, isFalse);
      expect(store.entries, isEmpty);
      expect(store.removes, 1);
      expect(jsonDecode(utf8.decode(mutations(wire).single.body!)), {
        'requestId': original,
        'body': body,
      });
    },
  );
  test('failed or lost response remains pending across new controller; lookup only clears exact committed', () async {
    final wire = f.FakeWire();
    final store = Store();
    final c = await durable(wire, store);
    wire.onRequest = (call) => call.path == f.messagePath
        ? throw StateError('synthetic lost response')
        : wire.normal(call);
    await expectLater(
      c.sendMessage(target: 'session-one', requestId: original, text: body),
      denied('outcome_unknown'),
    );
    expect(store.entries, [sample()]);
    expect(store.removes, 0);
    final next = f.FakeWire();
    final resumed = await durable(next, store);
    await expectLater(
      resumed.sendMessage(target: 'session-one', requestId: other, text: body),
      denied('pending_original'),
    );
    expect(mutations(next), isEmpty);
    next.onRequest = (call) => call.path == f.recoveryPath
        ? f.jsonReply(200, {
            'state': 'committed',
            'result': {...f.messageReceipt(), 'replayed': true},
          })
        : next.normal(call);
    final recovered = await resumed.recover(sample());
    expect(recovered.status, RemoteDurableStatus.committed);
    expect(store.entries, isEmpty);
    expect(mutations(next), isEmpty);
    expect(jsonDecode(utf8.decode(next.calls.last.body!)), sample().lookup);
  });
  test('unknown metadata never hides foreign actor or mutated original; no consent no retry', () async {
    final wire = f.FakeWire();
    final store = Store()
      ..entries.add(sample(binding: RemoteOutboxScope(f.scope, f.otherActor)));
    final c = await durable(wire, store);
    await expectLater(c.pending(), denied('outbox_conflict'));
    expect(mutations(wire), isEmpty);
    store.entries
      ..clear()
      ..add(sample());
    expect(
      () => c.retryOriginal(
        sample(),
        confirmedOriginal: false,
        messageText: body,
      ),
      denied('consent_required'),
    );
    expect(
      () => c.retryOriginal(
        sample(),
        confirmedOriginal: true,
        messageText: 'different',
      ),
      denied('outbox_conflict'),
    );
    expect(mutations(wire), isEmpty);
    expect(store.removes, 0);
    final result = await c.recover(sample());
    expect(result.status, RemoteDurableStatus.notRecorded);
    expect(store.entries, [sample()]);
    expect(mutations(wire), isEmpty);
  });
  test(
    'explicit same key retry rechecks lookup, never regenerates key, once only',
    () async {
      final wire = f.FakeWire();
      final store = Store()..entries.add(sample());
      final c = await durable(wire, store);
      final result = await c.retryOriginal(
        sample(),
        confirmedOriginal: true,
        messageText: body,
      );
      expect(result.status, RemoteDurableStatus.committed);
      expect(store.entries, isEmpty);
      expect(wire.calls.where((x) => x.path == f.recoveryPath).length, 1);
      expect(
        jsonDecode(utf8.decode(mutations(wire).single.body!))['requestId'],
        original,
      );
    },
  );
  test('explicit retry conflict or already committed never resends, known receipt cleanup failure remains committed', () async {
    final wire = f.FakeWire();
    final store = Store()..entries.add(sample());
    final c = await durable(wire, store);
    wire.onRequest = (call) => call.path == f.recoveryPath
        ? f.jsonReply(200, {'state': 'conflict'})
        : wire.normal(call);
    expect(
      (await c.retryOriginal(
        sample(),
        confirmedOriginal: true,
        messageText: body,
      )).status,
      RemoteDurableStatus.conflict,
    );
    expect(store.entries, [sample()]);
    expect(mutations(wire), isEmpty);
    store.failRemove = true;
    wire.onRequest = (call) => call.path == f.recoveryPath
        ? f.jsonReply(200, {
            'state': 'committed',
            'result': {...f.messageReceipt(), 'replayed': true},
          })
        : wire.normal(call);
    final known = await c.retryOriginal(
      sample(),
      confirmedOriginal: true,
      messageText: body,
    );
    expect(known.status, RemoteDurableStatus.committed);
    expect(known.pendingMetadata, isTrue);
    expect(store.entries, [sample()]);
    expect(mutations(wire), isEmpty);
  });
  test('decision exact persisted revision/digest/choice and receipt before removal', () async {
    final wire = f.FakeWire();
    final store = Store();
    final c = await durable(wire, store);
    wire.onRequest = (call) {
      if (call.path == f.decisionPath) {
        expect(store.entries.single, sample(kind: RemoteOutboxKind.decision));
        return f.jsonReply(200, decisionReceipt());
      }
      return wire.normal(call);
    };
    final result = await c.decide(
      target: 'action-one',
      requestId: original,
      revision: 1,
      digest: fixtureDigest,
      choice: 'reject',
    );
    expect(result.status, RemoteDurableStatus.committed);
    expect(store.entries, isEmpty);
  });
  test(
    'close during storage write leaves metadata and does not send',
    () async {
      final wire = f.FakeWire();
      final store = Store()..delayedPut = Completer<void>();
      final c = await durable(wire, store);
      final pending = c.sendMessage(
        target: 'session-one',
        requestId: original,
        text: body,
      );
      final check = expectLater(pending, denied('actor_unverified'));
      await f.until(() => store.puts == 1);
      await c.session.close();
      store.delayedPut!.complete();
      await check;
      expect(mutations(wire), isEmpty);
      expect(store.entries, [sample()]);
    },
  );
  test(
    'store deadline leaves possibly published metadata but never dispatches',
    () async {
      final wire = f.FakeWire();
      final store = Store()..delayedPut = Completer<void>();
      final c = RemoteDurableSession(
        session: await f.verified(wire),
        store: store,
        now: () => f.clock,
        storageTimeout: const Duration(milliseconds: 30),
      );
      await expectLater(
        c.sendMessage(target: 'session-one', requestId: original, text: body),
        denied('outbox_storage'),
      );
      expect(mutations(wire), isEmpty);
      expect(store.entries, [sample()]);
      store.delayedPut!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(mutations(wire), isEmpty);
    },
  );
  test('first definite rejection clears exact metadata; refused recovery or later retry is still unknown', () async {
    final wire = f.FakeWire();
    final store = Store();
    final c = await durable(wire, store);
    wire.onRequest = (call) => call.path == f.messagePath
        ? f.jsonReply(400, {'error': 'bad', 'message': 'synthetic'})
        : wire.normal(call);
    final first = await c.sendMessage(
      target: 'session-one',
      requestId: original,
      text: body,
    );
    expect(first.status, RemoteDurableStatus.rejected);
    expect(first.pendingMetadata, isFalse);
    expect(store.entries, isEmpty);
    store.entries.add(sample());
    await expectLater(
      c.retryOriginal(sample(), confirmedOriginal: true, messageText: body),
      denied('outcome_unknown'),
    );
    expect(store.entries, [sample()]);
    final next = f.FakeWire();
    final resumed = await durable(next, store);
    next.onRequest = (call) => call.path == f.recoveryPath
        ? f.jsonReply(401, {'error': 'denied'})
        : next.normal(call);
    await expectLater(resumed.recover(sample()), denied('outcome_unknown'));
    expect(store.entries, [sample()]);
    expect(mutations(next), isEmpty);
  });
  test('injected unsafe store error cannot become an exposed exception code', () async {
    final c = await durable(f.FakeWire(), Store());
    // The public exception formatter itself must redact any unrecognized code.
    expect(
      const RemoteOutboxException('synthetic-secret').toString(),
      'Remote outbox: outbox_storage',
    );
    expect(await c.pending(), isEmpty);
  });
}
