import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:axis_client/native_remote_wire.dart';
import 'package:axis_client/remote_session.dart';
import 'package:flutter_test/flutter_test.dart';

const clock = 1700000000000;
const actor = 'remote-01234567-89ab-4cde-8fab-0123456789ab';
const otherActor = 'remote-11234567-89ab-4cde-8fab-0123456789ab';
final token = base64Url.encode(List<int>.filled(32, 17)).replaceAll('=', '');
final inviteCode = base64Url
    .encode(List<int>.filled(32, 23))
    .replaceAll('=', '');
final scope = RemoteScope.fromJson({
  'endpoint': 'https://192.168.20.9:8789',
  'tlsFingerprint': 'a' * 64,
  'runtimeId': 'b' * 64,
  'journalId': 'c' * 64,
});
final invitation = RemoteInvitation.fromJson({
  'v': 1,
  ...scope.toJson(),
  'code': inviteCode,
  'expiresAt': clock + 300000,
});
const identityPath = '/api/remote/identity';
const healthPath = '/api/health';
const pairPath = '/api/remote/pair';
const statePath = '/api/state';
const messagePath = '/api/sessions/session-one/messages';
const decisionPath = '/api/actions/action-one/decisions';
const recoveryPath = '/api/recovery/lookup';
final message = <String, dynamic>{'requestId': 'a' * 48, 'body': 'original'};
final decision = <String, dynamic>{
  'decisionId': 'b' * 48,
  'revision': 1,
  'digest': 'c' * 64,
  'choice': 'reject',
};
Map<String, dynamic> identity() => {
  'runtimeId': scope.runtimeId,
  'journalId': scope.journalId,
  'tlsFingerprint': scope.tlsFingerprint,
};
Map<String, dynamic> device({String id = actor, String role = 'approver'}) => {
  'id': id,
  'name': 'Synthetic phone',
  'role': role,
};
Map<String, dynamic> pairBody({String id = actor, String role = 'approver'}) =>
    {
      'device': {
        ...device(id: id, role: role),
        'createdAt': clock,
        'expiresAt': clock + 86400000,
        'revokedAt': null,
      },
      'token': token,
    };
Map<String, dynamic> stateBody({String id = actor, String role = 'approver'}) =>
    {
      'device': device(id: id, role: role),
      'sessions': <Object>[],
      'actions': <Object>[],
      'events': <Object>[],
      'sequence': 1,
      'serverTime': clock,
      'workbench': {
        'mode': 'scripted-demo',
        'modelCalls': 0,
        'projects': <Object>[],
        'sessions': <Object>[],
        'selectedSessionId': null,
        'messages': <Object>[],
        'actions': <Object>[],
      },
    };
Map<String, dynamic> messageReceipt() => {
  'sessionId': 'session-one',
  'messageId': 'message-one',
  'replyId': 'reply-one',
  'replayed': false,
};

Map<String, dynamic> decisionReceipt({bool replayed = false}) => {
  'id': 'action-one',
  'sessionId': 'session-one',
  'kind': 'demo_marker',
  'title': 'Synthetic marker',
  'description': 'No external action',
  'revision': 1,
  'digest': 'c' * 64,
  'status': 'rejected',
  'createdAt': clock - 1000,
  'decidedAt': clock,
  'decidedBy': actor,
  'effectCount': 0,
  'replayed': replayed,
};

Map<String, dynamic> decisionLookup() => {
  'type': 'decision',
  'actionId': 'action-one',
  ...decision,
};

Map<String, dynamic> messageLookup() => {
  'type': 'workspace',
  'requestId': message['requestId'],
  'kind': 'message',
  'target': 'session-one',
  'digest': 'd' * 64,
};

RemoteWireResponse jsonReply(int status, Object? value) => RemoteWireResponse(
  status,
  Uint8List.fromList(utf8.encode(jsonEncode(value))),
);

typedef WireCall = ({
  String handle,
  String method,
  String path,
  Uint8List? body,
  String? bearer,
  int timeoutMs,
});

final class FakeWire implements RemoteWire {
  final calls = <WireCall>[];
  final opens = <RemoteScope>[];
  final closes = <String>[];
  static const handle = '01234567-89ab-4cde-8fab-0123456789ab';
  Future<String> Function()? onOpen;
  FutureOr<RemoteWireResponse> Function(WireCall call)? onRequest;
  @override
  Future<String> open(RemoteScope scope) {
    opens.add(scope);
    return onOpen == null ? Future.value(handle) : onOpen!();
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
    final call = (
      handle: handle,
      method: method,
      path: path,
      body: body == null ? null : Uint8List.fromList(body),
      bearer: bearer,
      timeoutMs: timeoutMs,
    );
    calls.add(call);
    final callback = onRequest;
    return callback == null ? normal(call) : callback(call);
  }

  @override
  Future<void> close(String handle) async => closes.add(handle);

  RemoteWireResponse normal(WireCall call) {
    if (call.path == identityPath) return jsonReply(200, identity());
    if (call.path == healthPath) {
      return jsonReply(200, {
        'ok': true,
        'transport': 'synthetic-remote-tls-v1',
      });
    }
    if (call.path == pairPath) return jsonReply(201, pairBody());
    if (call.path.startsWith(statePath)) return jsonReply(200, stateBody());
    if (call.path == messagePath) return jsonReply(201, messageReceipt());
    if (call.path == recoveryPath) {
      return jsonReply(200, {'state': 'not_recorded'});
    }
    throw StateError('unexpected synthetic path');
  }
}

RemoteSession fresh(FakeWire wire) => RemoteSession(
  scope: scope,
  wire: wire,
  now: () => clock,
  timeout: const Duration(seconds: 2),
);

Future<RemoteSession> opened(FakeWire wire) async {
  final s = fresh(wire);
  addTearDown(s.close);
  await s.open();
  return s;
}

Future<RemoteSession> verified(FakeWire wire) async {
  final s = await opened(wire);
  await s.restore(actorId: actor, token: token);
  expect(s.isActorVerified, isTrue);
  return s;
}

Future<void> denied(Future<dynamic> operation) async {
  await expectLater(
    operation,
    throwsA(anyOf(isA<RemoteTransportException>(), isA<FormatException>())),
  );
}

Future<void> until(bool Function() predicate) async {
  for (var i = 0; i < 40; i++) {
    if (predicate()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('synthetic request was not observed');
}

void main() {
  test(
    'identity mismatch closes exact handle before any invite or bearer',
    () async {
      for (final key in ['runtimeId', 'journalId', 'tlsFingerprint']) {
        final wire = FakeWire()
          ..onRequest = (call) =>
              jsonReply(200, {...identity(), key: 'd' * 64});
        final s = fresh(wire);
        await denied(s.open());
        expect(s.isClosed, isTrue);
        expect(wire.calls.map((c) => c.path), [identityPath]);
        expect(wire.calls.single.bearer, isNull);
        expect(wire.calls.single.body, isNull);
        expect(wire.closes, [FakeWire.handle]);
      }
    },
  );

  test('fresh identity gate before pair and before restored bearer', () async {
    for (final restoring in [false, true]) {
      final wire = FakeWire();
      final s = await opened(wire);
      wire.onRequest = (call) =>
          jsonReply(200, {...identity(), 'journalId': 'd' * 64});
      await denied(
        restoring
            ? s.restore(actorId: actor, token: token)
            : s.pair(invitation, name: 'Synthetic phone'),
      );
      expect(wire.calls.map((c) => c.path), [identityPath, identityPath]);
      expect(
        wire.calls.every((c) => c.bearer == null && c.body == null),
        isTrue,
      );
      expect(s.isClosed, isTrue);
    }
  });

  test('pair once, only exact identity receipt; requires authenticated state before any mutation', () async {
    final wire = FakeWire();
    final s = await opened(wire);
    final paired = await s.pair(invitation, name: 'Synthetic phone');
    expect(paired.status, 201);
    expect(s.actorId, actor);
    expect(s.isActorVerified, isFalse);
    expect(wire.calls.map((c) => c.path), [
      identityPath,
      identityPath,
      pairPath,
    ]);
    final pair = wire.calls.last;
    expect(pair.bearer, isNull);
    expect(jsonDecode(utf8.decode(pair.body!)), {
      'invitation': invitation.toJson(),
      'name': 'Synthetic phone',
    });
    final count = wire.calls.length;
    await denied(s.request('POST', messagePath, data: Map.of(message)));
    expect(wire.calls.length, count);
    final state = await s.state();
    expect(state.status, 200);
    expect(s.isActorVerified, isTrue);
    expect(wire.calls.last.bearer, token);
    expect(
      (await s.request('POST', messagePath, data: Map.of(message))).status,
      201,
    );
    expect(wire.calls.last.bearer, token);
    await denied(s.pair(invitation, name: 'Synthetic phone'));
    expect(wire.calls.where((c) => c.path == pairPath), hasLength(1));
  });

  test(
    'lost enrollment result is not retried; late receipt never binds actor',
    () async {
      final wire = FakeWire();
      final s = await opened(wire);
      wire.onRequest = (call) {
        if (call.path == pairPath) {
          throw StateError('synthetic secret should not appear');
        }
        return wire.normal(call);
      };
      await denied(s.pair(invitation, name: 'Synthetic phone'));
      expect(s.actorId, isNull);
      expect(s.isClosed, isTrue);
      await denied(s.pair(invitation, name: 'Synthetic phone'));
      expect(wire.calls.where((c) => c.path == pairPath), hasLength(1));
    },
  );

  test(
    'unexpected session error is closed and classified as request denied',
    () async {
      final wire = FakeWire();
      final session = await opened(wire);
      await session.pair(invitation, name: 'Synthetic phone');
      wire.onRequest = (call) => call.path.startsWith(statePath)
          ? throw StateError('synthetic raw error')
          : wire.normal(call);
      await expectLater(
        session.state(),
        throwsA(
          isA<RemoteTransportException>().having(
            (e) => e.code,
            'code',
            'request_denied',
          ),
        ),
      );
      expect(session.isClosed, true);
    },
  );

  test(
    'restore verifies expected actor, not any valid role or malformed state',
    () async {
      final candidates = [
        stateBody(id: otherActor),
        stateBody(role: 'admin'),
        {...stateBody(), 'workbench': 'bad'},
        {...stateBody(), 'sequence': '1'},
        {
          ...stateBody(),
          'workbench': {...stateBody()['workbench'] as Map, 'modelCalls': 0.0},
        },
        {
          ...stateBody(),
          'device': {'id': actor, 'role': 'approver'},
        },
      ];
      for (final candidate in candidates) {
        final wire = FakeWire();
        final s = await opened(wire);
        wire.onRequest = (call) => call.path == statePath
            ? jsonReply(200, candidate)
            : wire.normal(call);
        await denied(s.restore(actorId: actor, token: token));
        expect(s.isActorVerified, isFalse);
        expect(s.actorId, isNull);
        final count = wire.calls.length;
        await denied(s.request('POST', decisionPath, data: Map.of(decision)));
        expect(wire.calls.length, count);
        expect(wire.calls.where((c) => c.method == 'POST'), isEmpty);
      }
    },
  );

  test(
    'verified actor and bearer cannot be rebound by a second restore or pair',
    () async {
      final wire = FakeWire();
      final s = await verified(wire);
      final count = wire.calls.length;
      final otherToken = base64Url
          .encode(List<int>.filled(32, 19))
          .replaceAll('=', '');
      await denied(s.restore(actorId: otherActor, token: otherToken));
      await denied(s.pair(invitation, name: 'Synthetic phone'));
      expect(wire.calls.length, count);
      expect(
        wire.calls
            .where((c) => c.bearer != null)
            .every((c) => c.bearer == token),
        isTrue,
      );
    },
  );

  test('route allowlist denies absolute URL, admin, encoded IDs and query ambiguity without wire request', () async {
    final wire = FakeWire();
    final s = await verified(wire);
    final count = wire.calls.length;
    for (final path in [
      'https://192.168.20.9:8789/api/state',
      '/api/state?sessionId=a&extra=x',
      '/api/state?sessionId=%61',
      '/api/state/',
      '/api/state\n',
      '/api/host/stop',
      '/api/pair-codes',
      '/api/projects',
      '/api/remote/pair',
      '/api/actions/a/decisions/',
    ]) {
      await denied(s.request('GET', path));
      await denied(s.request('POST', path, data: Map.of(message)));
    }
    expect(wire.calls.length, count);
  });

  test('payload bytes freeze before identity and single-flight blocks concurrent operations', () async {
    final wire = FakeWire();
    final s = await verified(wire);
    final gate = Completer<RemoteWireResponse>();
    wire.onRequest = (call) =>
        call.path == identityPath ? gate.future : wire.normal(call);
    final mutable = Map<String, dynamic>.of(message);
    final pending = s.request('POST', messagePath, data: mutable);
    await until(() => wire.calls.last.path == identityPath);
    mutable['body'] = 'CHANGED';
    final count = wire.calls.length;
    await denied(s.state());
    expect(wire.calls.length, count);
    gate.complete(jsonReply(200, identity()));
    expect((await pending).status, 201);
    expect(jsonDecode(utf8.decode(wire.calls.last.body!)), message);
    expect(wire.calls.last.bearer, token);
  });

  test('close while wire open is delayed closes the late handle instead of issuing identity', () async {
    final delayed = Completer<String>();
    final wire = FakeWire()..onOpen = () => delayed.future;
    final s = fresh(wire);
    final opening = denied(s.open());
    await until(() => wire.opens.isNotEmpty);
    final closing = s.close();
    delayed.complete(FakeWire.handle);
    await closing;
    await opening;
    expect(s.isClosed, isTrue);
    expect(wire.closes, [FakeWire.handle]);
    expect(wire.calls, isEmpty);
  });

  test(
    'close at synchronous native handle publication releases exactly once',
    () async {
      // The sync completer runs the wire.open then callback before returning.
      // Closing immediately afterward targets the window before _wait resumes.
      final delayed = Completer<String>.sync();
      final wire = FakeWire()..onOpen = () => delayed.future;
      final s = fresh(wire);
      final opening = denied(s.open());
      await until(() => wire.opens.isNotEmpty);
      delayed.complete(FakeWire.handle);
      await s.close();
      await opening;
      await Future<void>.delayed(Duration.zero);
      expect(s.isClosed, isTrue);
      expect(wire.closes, [FakeWire.handle]);
      // Completing synchronously may dispatch the credential-free identity
      // GET before close. It must never dispatch any secret request.
      expect(wire.calls.length, lessThanOrEqualTo(1));
      expect(
        wire.calls.every(
          (c) => c.path == identityPath && c.bearer == null && c.body == null,
        ),
        isTrue,
      );
    },
  );

  test('close during identity prevents secret dispatch even when valid identity arrives late', () async {
    final wire = FakeWire();
    final s = await verified(wire);
    final delayed = Completer<RemoteWireResponse>();
    wire.onRequest = (call) => delayed.future;
    final pending = denied(
      s.request('POST', messagePath, data: Map.of(message)),
    );
    await until(() => wire.calls.last.path == identityPath);
    await s.close();
    delayed.complete(jsonReply(200, identity()));
    await pending;
    expect(s.isClosed, isTrue);
    expect(s.actorId, isNull);
    expect(wire.calls.where((c) => c.method == 'POST'), isEmpty);
    expect(wire.closes, [FakeWire.handle]);
  });

  test(
    'close during POST invalidates late success instead of reporting committed',
    () async {
      final wire = FakeWire();
      final s = await verified(wire);
      final delayed = Completer<RemoteWireResponse>();
      wire.onRequest = (call) =>
          call.path == messagePath ? delayed.future : wire.normal(call);
      final pending = denied(
        s.request('POST', messagePath, data: Map.of(message)),
      );
      await until(() => wire.calls.last.path == messagePath);
      expect(wire.calls.last.bearer, token);
      await s.close();
      delayed.complete(jsonReply(201, messageReceipt()));
      await pending;
      expect(s.isClosed, isTrue);
      expect(s.actorId, isNull);
      expect(wire.calls.where((c) => c.path == messagePath), hasLength(1));
    },
  );

  test('bad successful receipt, redirect and server error cannot become success or replay', () async {
    for (final bad in [
      jsonReply(201, {...messageReceipt(), 'messageId': 12}),
      jsonReply(201, {...messageReceipt(), 'sessionId': 'different-session'}),
      jsonReply(201, {...messageReceipt(), 'replayed': 'false'}),
      jsonReply(307, {'location': 'https://192.168.20.10:8789'}),
      jsonReply(500, {'error': 'private test text'}),
      RemoteWireResponse(201, Uint8List.fromList([255])),
    ]) {
      final wire = FakeWire();
      final s = await verified(wire);
      wire.onRequest = (call) =>
          call.path == messagePath ? bad : wire.normal(call);
      await denied(s.request('POST', messagePath, data: Map.of(message)));
      expect(s.isClosed, isTrue);
      expect(wire.calls.where((c) => c.path == messagePath), hasLength(1));
    }
  });
  test('malformed pairing success never binds bearer or actor', () async {
    final valid = pairBody();
    for (final body in [
      {...valid, 'token': 'not-canonical'},
      pairBody(role: 'admin'),
      pairBody(id: 'host-admin'),
      {
        ...valid,
        'device': {...valid['device'] as Map, 'expiresAt': clock},
      },
      {
        ...valid,
        'device': {...valid['device'] as Map, 'revokedAt': clock},
      },
      {...valid, 'secretExtra': 'never trusted'},
    ]) {
      final wire = FakeWire();
      final s = await opened(wire);
      wire.onRequest = (call) =>
          call.path == pairPath ? jsonReply(201, body) : wire.normal(call);
      await denied(s.pair(invitation, name: 'Synthetic phone'));
      expect(s.isClosed, isTrue);
      expect(s.actorId, isNull);
      expect(wire.calls.where((c) => c.path == pairPath), hasLength(1));
    }
  });

  test('close during pairing discards late credential receipt', () async {
    final wire = FakeWire();
    final s = await opened(wire);
    final delayed = Completer<RemoteWireResponse>();
    wire.onRequest = (call) =>
        call.path == pairPath ? delayed.future : wire.normal(call);
    final result = denied(s.pair(invitation, name: 'Synthetic phone'));
    await until(() => wire.calls.last.path == pairPath);
    await s.close();
    delayed.complete(jsonReply(201, pairBody()));
    await result;
    expect(s.actorId, isNull);
    expect(s.isActorVerified, isFalse);
    expect(wire.calls.where((c) => c.path == pairPath), hasLength(1));
  });

  test('verified decision and recovery must match exact target, actor, choice, revision, effect and replay', () async {
    final wire = FakeWire();
    final s = await verified(wire);
    wire.onRequest = (call) {
      if (call.path == decisionPath) return jsonReply(200, decisionReceipt());
      if (call.path == recoveryPath) {
        return jsonReply(200, {
          'state': 'committed',
          'result': decisionReceipt(replayed: true),
        });
      }
      return wire.normal(call);
    };
    final response = await s.request(
      'POST',
      decisionPath,
      data: Map.of(decision),
    );
    expect(response.body['effectCount'], 0);
    final recovered = await s.request(
      'POST',
      recoveryPath,
      data: decisionLookup(),
    );
    expect(recovered.body['state'], 'committed');
    expect(recovered.body['result']['replayed'], true);
    for (final change in <Map<String, dynamic>>[
      {'id': 'other-action'},
      {'revision': 2},
      {'digest': 'd' * 64},
      {'status': 'succeeded'},
      {'effectCount': 1},
      {'decidedBy': otherActor},
      {'replayed': 'true'},
    ]) {
      final fake = FakeWire();
      final session = await verified(fake);
      fake.onRequest = (call) => call.path == decisionPath
          ? jsonReply(200, {...decisionReceipt(), ...change})
          : fake.normal(call);
      await denied(
        session.request('POST', decisionPath, data: Map.of(decision)),
      );
      expect(session.isClosed, isTrue);
      expect(fake.calls.where((c) => c.path == decisionPath), hasLength(1));
    }
  });

  test('recovery cannot invent committed from terminal status or incomplete result', () async {
    for (final body in [
      {
        'state': 'committed',
        'result': {...messageReceipt(), 'replayed': false},
      },
      {
        'state': 'committed',
        'result': {...messageReceipt(), 'sessionId': 'wrong', 'replayed': true},
      },
      {'state': 'not_recorded', 'result': messageReceipt()},
      {'state': 'succeeded'},
    ]) {
      final wire = FakeWire();
      final s = await verified(wire);
      wire.onRequest = (call) =>
          call.path == recoveryPath ? jsonReply(200, body) : wire.normal(call);
      await denied(s.request('POST', recoveryPath, data: messageLookup()));
      expect(s.isClosed, isTrue);
    }
  });

  test('known 4xx errors are sanitized; unauthorized closes cannot submit another request', () async {
    final wire = FakeWire();
    final s = await verified(wire);
    wire.onRequest = (call) => call.path == messagePath
        ? jsonReply(401, {'error': 'private error details', 'message': token})
        : wire.normal(call);
    final rejection = await s.request(
      'POST',
      messagePath,
      data: Map.of(message),
    );
    expect(rejection.status, 401);
    expect(rejection.body, {'error': 'remote_rejected'});
    expect(s.isClosed, isTrue);
    expect(s.actorId, isNull);
    final count = wire.calls.length;
    await denied(s.request('POST', messagePath, data: Map.of(message)));
    expect(wire.calls.length, count);
  });
  test('duplicate identity or enrollment JSON keys fail closed before binding secrets', () async {
    final identityWire = FakeWire()
      ..onRequest = (_) {
        final encoded = jsonEncode(identity());
        final duplicate =
            '${encoded.substring(0, encoded.length - 1)},"journalId":"${scope.journalId}"}';
        return RemoteWireResponse(
          200,
          Uint8List.fromList(utf8.encode(duplicate)),
        );
      };
    final badIdentity = fresh(identityWire);
    await denied(badIdentity.open());
    expect(badIdentity.isClosed, isTrue);
    expect(identityWire.calls.single.bearer, isNull);

    final pairWire = FakeWire();
    final badPair = await opened(pairWire);
    pairWire.onRequest = (call) {
      if (call.path != pairPath) return pairWire.normal(call);
      final encoded = jsonEncode(pairBody());
      final duplicate =
          '${encoded.substring(0, encoded.length - 1)},"token":"$token"}';
      return RemoteWireResponse(
        201,
        Uint8List.fromList(utf8.encode(duplicate)),
      );
    };
    await denied(badPair.pair(invitation, name: 'Synthetic phone'));
    expect(badPair.isClosed, isTrue);
    expect(badPair.actorId, isNull);
    expect(pairWire.calls.where((c) => c.path == pairPath), hasLength(1));
  });
}
