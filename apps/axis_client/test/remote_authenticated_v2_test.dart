import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:axis_client/native_remote_wire.dart';
import 'package:axis_client/remote_contract.dart';
import 'package:axis_client/remote_enrollment_v2.dart';
import 'package:axis_client/remote_authenticated_v2.dart';
import 'package:flutter_test/flutter_test.dart';

const at = 1800000000000;
const actor = 'remote-00000000-0000-4000-8000-000000000001';
const other = 'remote-00000000-0000-4000-8000-000000000002';
const key =
    'BGsX0fLhLEJH-Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT-NC4v4af5uO5-tKfA-eFivOM1drMV7Oy7ZAaDe_UfU';
const fingerprint =
    '698bea63dc44a344663ff1429aea10842df27b6b991ef25866b2c6c02cdcc5be';
final token = base64Url.encode(List<int>.filled(32, 1)).replaceAll('=', '');
final scope = RemoteScope.fromJson({
  'endpoint': 'https://192.168.1.2:8044',
  'tlsFingerprint': 'a' * 64,
  'runtimeId': 'b' * 64,
  'journalId': 'c' * 64,
});
final health = {
  'ok': true,
  'transport': 'synthetic-remote-tls-v2',
  'capabilities': ['history-v1', 'enrollment-v2'],
};
final identity = {
  'runtimeId': scope.runtimeId,
  'journalId': scope.journalId,
  'tlsFingerprint': scope.tlsFingerprint,
};
final pinned = RemoteVerifiedV2.fromPinnedResponses(
  nativeVerifiedScope: scope,
  health: jsonEncode(health),
  identity: jsonEncode(identity),
);
RemoteCredentialV2 credential() => RemoteCredentialV2.parse(
  jsonEncode({
    'version': 2,
    ...scope.toJson(),
    'actorId': actor,
    'role': 'approver',
    'deviceCreatedAt': at - 1000,
    'credentialIssuedAt': at,
    'expiresAt': at + 86400000,
    'installationFingerprint': fingerprint,
    'token': token,
  }),
  verified: pinned,
  nativePublicKey: key,
  now: at,
);
RemoteWireResponse reply(Object data, [int status = 200]) => RemoteWireResponse(
  status,
  Uint8List.fromList(utf8.encode(jsonEncode(data))),
);
Map<String, dynamic> state({
  String who = actor,
  String selected = 's-1',
  int seq = 4,
  int time = at,
  String role = 'approver',
}) => {
  'device': {'id': who, 'name': 'Synthetic', 'role': role},
  'sessions': [],
  'actions': [],
  'events': [
    {'seq': seq},
  ],
  'sequence': seq,
  'serverTime': time,
  'workbench': {
    'mode': 'scripted-demo',
    'modelCalls': 0,
    'projects': [
      {'id': 'p-1'},
    ],
    'sessions': [
      {'id': 's-1', 'projectId': 'p-1'},
      {'id': 's-2', 'projectId': 'p-1'},
    ],
    'selectedSessionId': selected,
    'messages': [
      {'seq': 1, 'sessionId': selected},
    ],
    'actions': [
      {'sessionId': selected},
    ],
  },
};

class Wire implements RemoteWire {
  final paths = <String>[], bearers = <String?>[], closed = <String>[];
  RemoteWireResponse h = reply(health), i = reply(identity), s = reply(state());
  Completer<RemoteWireResponse>? pendingState;
  Completer<String>? pendingOpen;
  String? invalidateAfterState;
  @override
  Future<String> open(RemoteScope requested) async {
    expect(requested, scope);
    return pendingOpen == null
        ? '00000000-0000-4000-8000-000000000001'
        : pendingOpen!.future;
  }

  @override
  Future<RemoteWireResponse> request({
    required String handle,
    required String method,
    required String path,
    Uint8List? body,
    String? bearer,
    required int timeoutMs,
  }) async {
    expect(method, 'GET');
    expect(body, isNull);
    paths.add(path);
    bearers.add(bearer);
    if (path == '/api/health') {
      expect(bearer, isNull);
      return h;
    }
    if (path == '/api/remote/identity') {
      expect(bearer, isNull);
      return i;
    }
    expect(path, startsWith('/api/state'));
    expect(bearer, token);
    if (invalidateAfterState != null) {
      i = reply({...identity, 'journalId': invalidateAfterState});
    }
    return pendingState == null ? s : pendingState!.future;
  }

  @override
  Future<void> close(String handle) async {
    closed.add(handle);
  }
}

RemoteAuthenticatedV2 session(
  Wire wire, {
  int Function()? now,
  int floor = 0,
  String who = actor,
  RemoteScope? s,
  String pub = key,
  Duration timeout = const Duration(seconds: 1),
}) => RemoteAuthenticatedV2(
  scope: s ?? scope,
  expectedActorId: who,
  credential: credential(),
  nativePublicKey: pub,
  wire: wire,
  now: now ?? () => at,
  minimumSequence: floor,
  timeout: timeout,
);
Matcher error(String code) => throwsA(
  isA<RemoteTransportException>().having((e) => e.code, 'code', code),
);

void main() {
  test('known renewal profile works; in-flight capability downgrade closes before bearer', () async {
    final w = Wire();
    w.h = reply({
      ...health,
      'capabilities': ['history-v1', 'enrollment-v2', 'credential-renewal-v1'],
    });
    final s = session(w);
    await s.open();
    final snapshot = await s.readState();
    expect(snapshot.actorId, actor);
    final authenticated = w.bearers.whereType<String>().length;
    w.h = reply(health);
    await expectLater(s.readState(), error('capability_denied'));
    expect(s.isClosed, isTrue);
    expect(w.bearers.whereType<String>().length, authenticated);
  });
  test(
    'exact v2 preflight, scoped authenticated snapshot and reconnect floor',
    () async {
      final w = Wire(), s = session(w);
      await s.open();
      expect(s.isActorVerified, isFalse);
      expect(w.paths, ['/api/health', '/api/remote/identity']);
      expect(w.bearers, [null, null]);
      final result = await s.readState(sessionId: 's-1');
      expect(result.actorId, actor);
      expect(result.scope, scope);
      expect(result.sequence, 4);
      expect(result.selectedSessionId, 's-1');
      expect(s.isActorVerified, isTrue);
      expect(w.bearers.whereType<String>(), [token]);
      expect(w.paths, [
        '/api/health',
        '/api/remote/identity',
        '/api/health',
        '/api/remote/identity',
        '/api/state?sessionId=s-1',
        '/api/health',
        '/api/remote/identity',
      ]);
      expect(() => result.body['device']['id'] = other, throwsUnsupportedError);
      await s.close();
      final w2 = Wire()..s = reply(state(seq: 5, selected: 's-2')),
          s2 = session(w2, floor: s.lastSequence);
      await s2.open();
      expect((await s2.readState(sessionId: 's-2')).sequence, 5);
      await s2.close();
    },
  );
  test('wrong actor, scope, native key, v1/unknown capability or identity never sends bearer', () async {
    expect(() => session(Wire(), who: other), error('invalid_input'));
    expect(
      () => session(
        Wire(),
        s: RemoteScope.fromJson({...scope.toJson(), 'journalId': 'd' * 64}),
      ),
      error('invalid_input'),
    );
    for (final w in [
      Wire()..h = reply({...health, 'transport': 'synthetic-remote-tls-v1'}),
      Wire()
        ..h = reply({
          ...health,
          'capabilities': ['history-v1'],
        }),
      Wire()..i = reply({...identity, 'tlsFingerprint': 'd' * 64}),
      Wire()..i = reply({...identity, 'journalId': 'd' * 64}),
    ]) {
      final s = session(w);
      await expectLater(s.open(), error('capability_denied'));
      expect(s.isClosed, isTrue);
      expect(w.bearers.whereType<String>(), isEmpty);
    }
    final w = Wire(), s = session(w, pub: 'invalid-key');
    await expectLater(s.open(), error('scope_denied'));
    expect(w.bearers.whereType<String>(), isEmpty);
  });
  test(
    'exact credential-only fixture never authorizes a workbench read',
    () async {
      final w = Wire()
        ..h = reply({
          ...health,
          'capabilities': [
            'enrollment-v2',
            'credential-renewal-v1',
            'credential-only-v1',
          ],
        });
      final s = session(w);
      await expectLater(s.open(), error('capability_denied'));
      expect(w.paths, ['/api/health', '/api/remote/identity']);
      expect(w.bearers.whereType<String>(), isEmpty);
      expect(s.isClosed, isTrue);
      expect(s.isActorVerified, isFalse);
    },
  );
  test('expiry before and between preflight, read and publication; post-read journal mismatch', () async {
    final w = Wire(), s = session(w, now: () => at + 86400000);
    await expectLater(s.open(), error('credential_expired'));
    expect(w.paths, isEmpty);
    var time = at;
    final w2 = Wire(), s2 = session(w2, now: () => time);
    await s2.open();
    time = at + 86400000;
    await expectLater(s2.readState(), error('credential_expired'));
    expect(w2.bearers.whereType<String>(), isEmpty);
    final w3 = Wire()..pendingState = Completer<RemoteWireResponse>();
    time = at;
    final s3 = session(w3, now: () => time);
    await s3.open();
    final pending = s3.readState();
    final result = expectLater(pending, error('credential_expired'));
    await Future<void>.delayed(Duration.zero);
    time = at + 86400000;
    w3.pendingState!.complete(reply(state()));
    await result;
    expect(s3.isActorVerified, isFalse);
    final w4 = Wire()..invalidateAfterState = 'd' * 64;
    final s4 = session(w4);
    await s4.open();
    await expectLater(s4.readState(), error('capability_denied'));
    expect(s4.isActorVerified, isFalse);
  });
  test('wrong actor/role, session fallback, duplicate fields and revocation all close', () async {
    for (final entry in <(RemoteWireResponse, String)>[
      (reply(state(who: other)), 'actor_denied'),
      (reply(state(role: 'admin')), 'actor_denied'),
      (reply(state(selected: 's-2')), 'state_denied'),
      (
        RemoteWireResponse(
          200,
          Uint8List.fromList(
            utf8.encode(
              jsonEncode(state())
                  .replaceFirst('"sequence":4', '"sequence":3,"sequence":4'),
            ),
          ),
        ),
        'state_denied',
      ),
      (reply({'error': 'unauthorized'}, 401), 'revoked_or_denied'),
      (reply({'error': 'denied'}, 403), 'revoked_or_denied'),
      (reply({'error': 'journal_mismatch'}, 409), 'scope_denied'),
      (reply({'error': 'internal'}, 500), 'remote_rejected'),
    ]) {
      final w = Wire()..s = entry.$1;
      final s = session(w);
      await s.open();
      await expectLater(s.readState(sessionId: 's-1'), error(entry.$2));
      expect(s.isClosed, isTrue);
      expect(s.isActorVerified, isFalse);
      await expectLater(s.readState(), error('closed'));
      expect(w.bearers.whereType<String>().length, 1);
    }
  });
  test('stale sequence or clock is rejected, never overwrite accepted sequence floor', () async {
    final w = Wire(), s = session(w, floor: 5);
    await s.open();
    await expectLater(s.readState(), error('stale_state'));
    expect(s.lastSequence, 5);
    final w2 = Wire(), s2 = session(w2);
    await s2.open();
    await s2.readState();
    w2.s = reply(state(seq: 4, time: at - 1));
    await expectLater(s2.readState(), error('stale_state'));
    expect(s2.lastSequence, 4);
  });
  test(
    'close/timeout rejects late result and late native open is released',
    () async {
      final w = Wire()..pendingState = Completer<RemoteWireResponse>(),
          s = session(w);
      await s.open();
      final pending = s.readState(),
          result = expectLater(pending, error('closed'));
      await Future<void>.delayed(Duration.zero);
      await expectLater(s.readState(), error('busy'));
      await s.close();
      w.pendingState!.complete(reply(state()));
      await result;
      expect(s.isActorVerified, isFalse);
      expect(w.closed.length, 1);
      final w2 = Wire()..pendingOpen = Completer<String>(),
          s2 = session(w2, timeout: const Duration(milliseconds: 10));
      await expectLater(s2.open(), error('deadline'));
      w2.pendingOpen!.complete('00000000-0000-4000-8000-000000000001');
      await Future<void>.delayed(Duration.zero);
      expect(w2.closed.length, 1);
      expect(w2.paths, isEmpty);
    },
  );
}
