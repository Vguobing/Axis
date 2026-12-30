import 'dart:async';
import 'dart:convert';

import 'package:axis_client/remote_credentials.dart';
import 'package:axis_client/remote_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'remote_session_test.dart' as fx;

Map<String, dynamic> recordJson({
  RemoteScope? scope,
  int createdAt = fx.clock,
}) => {
  'version': 1,
  ...(scope ?? fx.scope).toJson(),
  'actorId': fx.actor,
  'role': 'approver',
  'createdAt': createdAt,
  'expiresAt': createdAt + 86400000,
  'token': fx.token,
};
RemoteCredentialRecord record({
  RemoteScope? scope,
  int createdAt = fx.clock,
  int now = fx.clock,
}) => RemoteCredentialRecord.fromJson(
  recordJson(scope: scope, createdAt: createdAt),
  now: now,
);
Matcher credentialError(String code) =>
    isA<RemoteCredentialException>().having((e) => e.code, 'code', code);
Matcher transportError(String code) =>
    isA<RemoteTransportException>().having((e) => e.code, 'code', code);

final class FakeCredentials implements RemoteCredentialsStore {
  RemoteCredentialRecord? value;
  int loads = 0, saves = 0, forgets = 0;
  Completer<RemoteCredentialRecord?>? pendingLoad;
  Completer<void>? pendingSave;
  RemoteCredentialException? loadError, saveError;
  @override
  Future<RemoteCredentialRecord?> load() async {
    loads++;
    if (loadError != null) throw loadError!;
    return pendingLoad == null ? value : await pendingLoad!.future;
  }

  @override
  Future<void> save(RemoteCredentialRecord record) async {
    saves++;
    if (saveError != null) throw saveError!;
    if (value != null &&
        jsonEncode(value!.toJson()) != jsonEncode(record.toJson())) {
      throw const RemoteCredentialException('conflict');
    }
    if (pendingSave != null) await pendingSave!.future;
    value = record;
  }

  @override
  Future<void> forget({required bool confirm}) async {
    forgets++;
    if (!confirm) throw const RemoteCredentialException('invalid_input');
    value = null;
  }
}

RemoteSession session(fx.FakeWire wire, {int Function()? now}) =>
    RemoteSession(scope: fx.scope, wire: wire, now: now ?? () => fx.clock);
Future<void> pair(RemoteSession value) async {
  await value.open();
  await value.pair(fx.invitation, name: 'Synthetic phone');
}

Future<void> verified(RemoteSession value) async {
  await pair(value);
  await value.state();
}

int secrets(fx.FakeWire wire) =>
    wire.calls.where((call) => call.bearer != null).length;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('exact immutable single-device credential schema, time and canonical secret', () {
    final data = recordJson(),
        parsed = RemoteCredentialRecord.fromJson(data, now: fx.clock);
    expect(parsed.toJson(), data);
    expect(parsed.isLiveAt(fx.clock + 86399999), isTrue);
    expect(parsed.isLiveAt(fx.clock + 86400000), isFalse);
    data['token'] = 'modified';
    expect(parsed.token, fx.token);
    expect(parsed.toString(), isNot(contains(fx.token)));
    for (final invalid in [
      {...recordJson(), 'extra': 1},
      {...recordJson()}..remove('token'),
      {...recordJson(), 'version': 1.0},
      {...recordJson(), 'role': 'admin'},
      {...recordJson(), 'actorId': 'host-admin'},
      {...recordJson(), 'token': 'A' * 42},
      {...recordJson(), 'token': '${'A' * 42}B'},
      {...recordJson(), 'tlsFingerprint': 'A' * 64},
      {...recordJson(), 'endpoint': 'https://127.0.0.1:8789'},
      {...recordJson(), 'expiresAt': fx.clock + 86400001},
      {...recordJson(), 'createdAt': fx.clock.toDouble()},
      {...recordJson(), 'createdAt': -1},
    ]) {
      expect(
        () => RemoteCredentialRecord.fromJson(invalid, now: fx.clock),
        throwsA(credentialError('corrupt')),
      );
    }
    expect(
      () => RemoteCredentialRecord.fromJson(
        recordJson(),
        now: fx.clock + 86400000,
      ),
      throwsA(credentialError('expired')),
    );
    expect(
      () => RemoteCredentialRecord.fromJson(recordJson(), now: fx.clock - 1),
      throwsA(credentialError('expired')),
    );
  });

  group('native channel only synthetic', () {
    const channel = MethodChannel('axis/remote-credentials');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late List<MethodCall> calls;
    late Object? Function(MethodCall) reply;
    final store = NativeRemoteCredentials(
      channel: channel,
      now: () => fx.clock,
    );
    setUp(() {
      calls = [];
      reply = (call) => null;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return reply(call);
      });
    });
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));
    test('exact null load, record load, explicit save and forget', () async {
      expect(await store.load(), isNull);
      reply = (call) => call.method == 'load' ? recordJson() : null;
      expect((await store.load())!.toJson(), recordJson());
      await store.save(record());
      await expectLater(
        store.forget(confirm: false),
        throwsA(credentialError('invalid_input')),
      );
      await store.forget(confirm: true);
      expect(calls.map((call) => call.method), [
        'load',
        'load',
        'save',
        'forget',
      ]);
      expect(calls[0].arguments, isNull);
      expect(calls[1].arguments, isNull);
      expect(calls[2].arguments, {'record': recordJson()});
      expect(calls[3].arguments, {'confirm': true});
    });
    test('unexpected native fields, corruption, locked/conflict errors and unknown codes fail closed', () async {
      for (final malformed in [
        true,
        {'version': 1},
        {...recordJson(), 'extra': true},
      ]) {
        reply = (call) => malformed;
        await expectLater(store.load(), throwsA(credentialError('corrupt')));
      }
      for (final code in [
        'locked',
        'corrupt',
        'expired',
        'unavailable',
        'conflict',
        'storage_denied',
      ]) {
        reply = (call) => throw PlatformException(
          code: code,
          message: fx.token,
          details: fx.token,
        );
        await expectLater(store.load(), throwsA(credentialError(code)));
      }
      for (final stage in [
        'metadata_profile',
        'sync_unsupported_type',
        'sync_nonzero',
      ]) {
        reply = (call) => throw PlatformException(
          code: 'corrupt',
          message: fx.token,
          details: stage,
        );
        await expectLater(
          store.load(),
          throwsA(
            isA<RemoteCredentialException>()
                .having((e) => e.code, 'code', 'corrupt')
                .having((e) => e.stage, 'safe stage', stage),
          ),
        );
      }
      reply = (call) =>
          throw PlatformException(code: 'corrupt', details: fx.token);
      await expectLater(
        store.load(),
        throwsA(
          isA<RemoteCredentialException>().having(
            (e) => e.stage,
            'unknown stage stripped',
            isNull,
          ),
        ),
      );
      reply = (call) =>
          throw PlatformException(code: fx.token, message: fx.token);
      await expectLater(
        store.load(),
        throwsA(credentialError('storage_denied')),
      );
      reply = (call) => true;
      await expectLater(
        store.save(record()),
        throwsA(credentialError('storage_denied')),
      );
      await expectLater(
        store.forget(confirm: true),
        throwsA(credentialError('storage_denied')),
      );
      final expired = record(now: fx.clock - 1, createdAt: fx.clock - 86400000);
      final before = calls.length;
      await expectLater(
        store.save(expired),
        throwsA(credentialError('expired')),
      );
      expect(calls.length, before);
    });
  });

  test('save requires explicit consent, exact actor state, complete enrollment metadata; raw restore cannot persist', () async {
    final wire = fx.FakeWire(),
        value = session(wire),
        store = FakeCredentials();
    await pair(value);
    final before = wire.calls.length;
    await expectLater(
      value.saveCredentials(store, consent: true),
      throwsA(credentialError('invalid_input')),
    );
    expect(wire.calls.length, before);
    expect(store.saves, 0);
    await value.state();
    final after = wire.calls.length;
    await expectLater(
      value.saveCredentials(store, consent: false),
      throwsA(credentialError('invalid_input')),
    );
    expect(wire.calls.length, after);
    expect(store.saves, 0);
    await value.saveCredentials(store, consent: true);
    expect(wire.calls.skip(after).map((x) => x.path), [
      fx.identityPath,
      fx.statePath,
    ]);
    expect(store.value!.toJson(), recordJson());
    expect(store.saves, 1);
    expect(value.isActorVerified, isTrue);
    await value.saveCredentials(store, consent: true);
    expect(store.saves, 2);
    expect(store.forgets, 0);
    await value.close();
    final raw = session(fx.FakeWire());
    await raw.open();
    await raw.restore(actorId: fx.actor, token: fx.token);
    await expectLater(
      raw.saveCredentials(store, consent: true),
      throwsA(credentialError('invalid_input')),
    );
    expect(store.saves, 2);
    await raw.close();
  });
  test('save revalidates actor and never overwrites conflicting or clears stored record', () async {
    final wire = fx.FakeWire(),
        value = session(wire),
        store = FakeCredentials();
    await verified(value);
    wire.onRequest = (call) => call.path == fx.statePath
        ? fx.jsonReply(200, fx.stateBody(id: fx.otherActor))
        : wire.normal(call);
    await expectLater(
      value.saveCredentials(store, consent: true),
      throwsA(transportError('actor_denied')),
    );
    expect(store.saves, 0);
    expect(value.isClosed, isTrue);
    final other = session(fx.FakeWire());
    await verified(other);
    store.saveError = const RemoteCredentialException('conflict');
    await expectLater(
      other.saveCredentials(store, consent: true),
      throwsA(credentialError('conflict')),
    );
    expect(other.isClosed, isTrue);
    expect(store.forgets, 0);
  });
  test('explicit restore load absent/mismatched/expired/locked/corrupt never transmits token or forgets', () async {
    final absent = session(fx.FakeWire());
    await absent.open();
    final empty = FakeCredentials();
    expect(await absent.restoreCredentials(empty), isNull);
    expect(absent.isOpen, isTrue);
    expect(empty.loads, 1);
    await absent.close();
    final mismatchScope = RemoteScope.fromJson({
      ...fx.scope.toJson(),
      'journalId': 'd' * 64,
    });
    final expired = record(createdAt: fx.clock - 86400000, now: fx.clock - 1);
    for (final item in [
      (record(scope: mismatchScope), 'conflict'),
      (expired, 'expired'),
    ]) {
      final wire = fx.FakeWire(),
          value = session(wire),
          store = FakeCredentials()..value = item.$1;
      await value.open();
      await expectLater(
        value.restoreCredentials(store),
        throwsA(credentialError(item.$2)),
      );
      expect(secrets(wire), 0);
      expect(value.isClosed, isTrue);
      expect(store.forgets, 0);
    }
    for (final error in ['locked', 'corrupt', 'unavailable']) {
      final wire = fx.FakeWire(),
          value = session(wire),
          store = FakeCredentials()
            ..loadError = RemoteCredentialException(error);
      await value.open();
      await expectLater(
        value.restoreCredentials(store),
        throwsA(credentialError(error)),
      );
      expect(secrets(wire), 0);
      expect(store.forgets, 0);
    }
  });
  test('exact explicit restore sends same token only after fresh identity and actor match', () async {
    final wire = fx.FakeWire(),
        value = session(wire),
        store = FakeCredentials()..value = record();
    await value.open();
    expect((await value.restoreCredentials(store))?.status, 200);
    expect(wire.calls.map((x) => x.path), [
      fx.identityPath,
      fx.identityPath,
      fx.statePath,
    ]);
    expect(wire.calls.last.bearer, fx.token);
    expect(value.actorId, fx.actor);
    expect(value.isActorVerified, isTrue);
    expect(store.saves, 0);
    await value.close();
    final wrong = fx.FakeWire(), bad = session(wrong);
    await bad.open();
    wrong.onRequest = (call) => call.path == fx.statePath
        ? fx.jsonReply(200, fx.stateBody(id: fx.otherActor))
        : wrong.normal(call);
    await expectLater(
      bad.restoreCredentials(store),
      throwsA(transportError('actor_denied')),
    );
    expect(bad.isClosed, isTrue);
    expect(store.forgets, 0);
  });
  test(
    'credential expires during fresh identity before secret transmission',
    () async {
      var now = fx.clock;
      final wire = fx.FakeWire(),
          value = session(wire, now: () => now),
          store = FakeCredentials()
            ..value = record(createdAt: fx.clock - 86399999);
      await value.open();
      wire.onRequest = (call) {
        if (call.path == fx.identityPath) now++;
        return wire.normal(call);
      };
      await expectLater(
        value.restoreCredentials(store),
        throwsA(credentialError('expired')),
      );
      expect(secrets(wire), 0);
      expect(value.isClosed, isTrue);
    },
  );
  test('close cancels pending load, ignores late result, and prevents competing operation', () async {
    final wire = fx.FakeWire(),
        value = session(wire),
        store = FakeCredentials()
          ..pendingLoad = Completer<RemoteCredentialRecord?>();
    await value.open();
    final operation = value.restoreCredentials(store);
    final failure = expectLater(operation, throwsA(transportError('closed')));
    await Future<void>.delayed(Duration.zero);
    expect(store.loads, 1);
    await expectLater(
      value.restoreCredentials(store),
      throwsA(transportError('busy')),
    );
    await value.close();
    store.pendingLoad!.complete(record());
    await failure;
    expect(secrets(wire), 0);
    expect(value.actorId, isNull);
    expect(store.forgets, 0);
    expect(wire.closes, hasLength(1));
  });
  test('close during explicit save ignores late native result, never automatically forgets/retries', () async {
    final wire = fx.FakeWire(),
        value = session(wire),
        store = FakeCredentials()..pendingSave = Completer<void>();
    await verified(value);
    final operation = value.saveCredentials(store, consent: true);
    final failure = expectLater(operation, throwsA(transportError('closed')));
    await Future<void>.delayed(Duration.zero);
    expect(store.saves, 1);
    await expectLater(value.state(), throwsA(transportError('busy')));
    await value.close();
    store.pendingSave!.complete();
    await failure;
    expect(value.isClosed, isTrue);
    expect(value.actorId, isNull);
    expect(store.forgets, 0);
    expect(store.saves, 1);
    expect(wire.closes, hasLength(1));
  });
}
