// Optional exact Swift TLS -> Node compact JSON -> Dart parser replay.
// AXIS_VERIFY_DART_V2_STATE=1 node --test tests/native-v2-state.test.mjs
// runs the live disposable fixture and provides its raw responses. Default
// suite exercises a fixed envelope of the same schema, not real transport.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:axis_client/native_remote_wire.dart';
import 'package:axis_client/remote_authenticated_v2.dart';
import 'package:axis_client/remote_contract.dart';
import 'package:axis_client/remote_enrollment_v2.dart';
import 'package:flutter_test/flutter_test.dart';

const _fixturePath = String.fromEnvironment('AXIS_STATE_REPLAY');
const _key =
    'BGsX0fLhLEJH-Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT-NC4v4af5uO5-tKfA-eFivOM1drMV7Oy7ZAaDe_UfU';
const _fingerprint =
    '698bea63dc44a344663ff1429aea10842df27b6b991ef25866b2c6c02cdcc5be';
const _actor = 'remote-00000000-0000-4000-8000-000000000001';
const _message =
    '本地合成消息 · slash / backslash \\ newline\n emoji 😀 separators \u2028\u2029 end';
const _at = 1800000000000;
Map<String, String> _fixture() => {
  'health': jsonEncode({
    'ok': true,
    'transport': 'synthetic-remote-tls-v2',
    'capabilities': ['history-v1', 'enrollment-v2'],
  }),
  'identity': jsonEncode({
    'runtimeId': 'a' * 64,
    'journalId': 'b' * 64,
    'tlsFingerprint': 'c' * 64,
  }),
  'state': jsonEncode({
    'device': {'id': _actor, 'name': 'Synthetic phone 😀', 'role': 'approver'},
    'sessions': [],
    'actions': [],
    'events': [
      {'seq': 1},
    ],
    'sequence': 1,
    'serverTime': _at,
    'workbench': {
      'mode': 'scripted-demo',
      'modelCalls': 0,
      'projects': [
        {'id': 'p-1'},
      ],
      'sessions': [
        {'id': 's-1', 'projectId': 'p-1'},
      ],
      'selectedSessionId': 's-1',
      'messages': [
        {'seq': 1, 'sessionId': 's-1', 'body': _message},
      ],
      'actions': [],
    },
  }),
};

class _Replay implements RemoteWire {
  _Replay(this.raw);
  final Map<String, String> raw;
  @override
  Future<String> open(RemoteScope scope) async =>
      '00000000-0000-4000-8000-000000000001';
  @override
  Future<void> close(String handle) async {}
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
    final field = path == '/api/health'
        ? 'health'
        : path == '/api/remote/identity'
        ? 'identity'
        : 'state';
    expect(bearer == null, field != 'state');
    return RemoteWireResponse(
      200,
      Uint8List.fromList(utf8.encode(raw[field]!)),
    );
  }
}

void main() {
  test(
    _fixturePath.isEmpty
        ? 'fixed compact v2 snapshot Unicode envelope replay'
        : 'exact disposable Swift TLS/Node snapshot bytes replay in Dart',
    () async {
      final raw = _fixturePath.isEmpty
          ? _fixture()
          : Map<String, String>.from(
              jsonDecode(File(_fixturePath).readAsStringSync()) as Map,
            );
      final i = jsonDecode(raw['identity']!) as Map<String, dynamic>;
      final snapshot = jsonDecode(raw['state']!) as Map<String, dynamic>;
      final actor = snapshot['device']['id'] as String,
          at = snapshot['serverTime'] as int,
          session = snapshot['workbench']['selectedSessionId'] as String;
      // Production Dart scope grammar intentionally denies test loopback. Replay
      // uses an inert private endpoint and exact captured TLS/journal IDs; the
      // fixture's state, health and identity response bytes are unchanged.
      final scope = RemoteScope.fromJson({
        'endpoint': 'https://192.168.1.2:8044',
        ...i,
      });
      final verified = RemoteVerifiedV2.fromPinnedResponses(
        nativeVerifiedScope: scope,
        health: raw['health']!,
        identity: raw['identity']!,
      );
      final token = base64Url
          .encode(List<int>.filled(32, 1))
          .replaceAll('=', '');
      final record = RemoteCredentialV2.parse(
        jsonEncode({
          'version': 2,
          ...scope.toJson(),
          'actorId': actor,
          'role': 'approver',
          'deviceCreatedAt': at - 1,
          'credentialIssuedAt': at,
          'expiresAt': at + 86400000,
          'installationFingerprint': _fingerprint,
          'token': token,
        }),
        verified: verified,
        nativePublicKey: _key,
        now: at,
      );
      final read = RemoteAuthenticatedV2(
        scope: scope,
        expectedActorId: actor,
        credential: record,
        nativePublicKey: _key,
        wire: _Replay(raw),
        now: () => at,
      );
      await read.open();
      final result = await read.readState(sessionId: session);
      expect(result.body, snapshot);
      expect(
        (result.body['workbench']['messages'] as List).any(
          (m) => m['body'] == _message,
        ),
        isTrue,
      );
      await read.close();
    },
  );
}
