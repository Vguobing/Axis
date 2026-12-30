import 'dart:convert';

import 'package:axis_client/remote_admin_v2.dart';
import 'package:axis_client/remote_contract.dart';
import 'package:axis_client/remote_device_list_v2.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

typedef Json = Map<String, dynamic>;
const start = 1800000000000, ttl = 86400000, at = start + ttl;
const actor = 'remote-12345678-1234-4123-8123-123456789abc';
const other = 'remote-12345678-1234-4123-8123-123456789abd';
const third = 'remote-12345678-1234-4123-8123-123456789abe';
final token = base64Url.encode(List.generate(32, (i) => i)).replaceAll('=', '');
String sign(String message) =>
    Hmac(sha256, utf8.encode(token)).convert(utf8.encode(message)).toString();
final identity = RemoteAdminV2Identity(
  runtimeId: sign('axis/runtime-identity/v1'),
  instanceId: 'b' * 64,
  journalId: 'c' * 64,
  port: 8788,
);
Json row({
  String id = actor,
  int v = 1,
  int created = start,
  int issued = start,
  int? revoked,
  String state = 'expired',
}) => {
  'id': id,
  'name': 'iPhone 15 Pro Max',
  'role': 'approver',
  'enrollmentVersion': v,
  'createdAt': created,
  'credentialIssuedAt': issued,
  'expiresAt': issued + ttl,
  'revokedAt': revoked,
  'authorizationState': state,
};
Json payload(List<Json> rows) => {
  'pairingVersion': 2,
  'runtimeId': identity.runtimeId,
  'journalId': identity.journalId,
  'observedAt': at,
  'devices': rows,
};
RemoteDeviceAuthorizationListV2 parse(Json raw) =>
    RemoteDeviceAuthorizationListV2.parse(
      raw,
      runtimeId: identity.runtimeId,
      journalId: identity.journalId,
    );
Matcher error(String code) =>
    isA<RemoteTransportException>().having((e) => e.code, 'code', code);
void main() {
  test('same labels keep exact distinct actors, V1 expiry at boundary and V2 renewal timestamps, revocation precedence', () {
    final data = parse(
      payload([
        row(),
        row(id: other, v: 2, issued: at, state: 'active'),
        row(
          id: third,
          v: 2,
          issued: start + 1,
          revoked: start + 2,
          state: 'revoked',
        ),
      ]),
    );
    expect(data.observedAt, at);
    expect(data.devices.map((d) => d.id), [actor, other, third]);
    expect(data.devices.map((d) => d.name).toSet(), {'iPhone 15 Pro Max'});
    expect(data.devices.map((d) => d.lifecycle), [
      RemoteAuthorizationLifecycle.expired,
      RemoteAuthorizationLifecycle.active,
      RemoteAuthorizationLifecycle.revoked,
    ]);
    expect(data.devices[1].createdAt, start);
    expect(data.devices[1].credentialIssuedAt, at);
    expect(() => data.devices.clear(), throwsUnsupportedError);
    expect(parse(payload([])).devices, isEmpty);
  });
  test('V1 response, unknown version, scope mismatch, unknown field, malformed times/lifecycle, duplicate or unsorted actor denied', () {
    for (final bad in [
      {
        'devices': [row()],
      },
      {
        ...payload([row()]),
        'pairingVersion': 2.0,
      },
      {
        ...payload([row()]),
        'pairingVersion': 1,
      },
      {
        ...payload([row()]),
        'runtimeId': 'f' * 64,
      },
      {
        ...payload([row()]),
        'journalId': 'f' * 64,
      },
      {
        ...payload([row()]),
        'observedAt': at - ttl - 1,
      },
      payload([
        {...row(), 'token': token},
      ]),
      payload([
        {...row(), 'id': 'host-admin'},
      ]),
      payload([
        {...row(), 'name': 'bad\nlabel'},
      ]),
      payload([
        {...row(), 'role': 'admin'},
      ]),
      payload([
        {...row(), 'credentialIssuedAt': start.toDouble()},
      ]),
      payload([row(issued: start + 1, state: 'active')]),
      payload([row(v: 2, issued: at + 1, state: 'active')]),
      payload([row(v: 2, issued: start - 1)]),
      payload([row(revoked: start - 1, state: 'revoked')]),
      payload([row(revoked: at + 1, state: 'revoked')]),
      payload([row(state: 'active')]),
      payload([row(revoked: at, state: 'expired')]),
      payload([row(), row()]),
      payload([row(id: other), row()]),
      payload(List.generate(1001, (_) => row())),
    ]) {
      expect(
        () => parse(bad),
        throwsA(error('remote_v2_device_list_unverified')),
      );
    }
  });
  test('explicit list capability + authenticated proof; exact read-only HMAC, no migration action', () {
    final health = <String, dynamic>{
      'ok': true,
      'protocol': 1,
      'host': '127.0.0.1',
      'capabilities': [
        'host-proof-v1',
        'journal-proof-v1',
        'remote-control-v1',
        'remote-control-v2',
      ],
    };
    RemoteAdminV2Attempt attempt() => RemoteAdminV2Attempt(
      identity: identity,
      consent: RemoteAdminV2Consent.readDevices(),
      confirmedAt: at,
    );
    RemoteAdminV2Request authenticate(RemoteAdminV2Attempt a, Json h) =>
        a.authorize(
          credential: token,
          healthSource: a.healthUri,
          health: h,
          proofSource: a.proofUri,
          proof: {
            'runtimeId': identity.runtimeId,
            'instanceId': identity.instanceId,
            'port': identity.port,
            'journalId': identity.journalId,
            'nonce': a.challenge,
            'proof': sign(
              [
                'axis/host-proof/v1',
                identity.runtimeId,
                identity.instanceId,
                '${identity.port}',
                a.challenge,
              ].join('\n'),
            ),
            'journalProof': sign(
              [
                'axis/journal-proof/v1',
                identity.runtimeId,
                identity.instanceId,
                '${identity.port}',
                a.challenge,
                identity.journalId,
              ].join('\n'),
            ),
          },
          now: at,
        );
    expect(
      () => authenticate(attempt(), health),
      throwsA(error('remote_v2_unverified')),
    );
    final r = authenticate(attempt(), {
      ...health,
      'capabilities': [
        ...health['capabilities'] as List,
        'remote-device-list-v2',
      ],
    });
    expect(r.uri.path, '/api/host/remote/devices-v2');
    final body = r.takeBody(destination: r.uri, now: at);
    expect(body['params'], {'pairingVersion': 2});
    expect(
      body['proof'],
      sign(
        jsonEncode([
          'axis/host-remote-control/v1',
          identity.runtimeId,
          identity.instanceId,
          identity.port,
          identity.journalId,
          body['nonce'],
          at,
          'devices-v2',
          [2],
        ]),
      ),
    );
    expect(
      r.acceptReply(source: r.uri, response: payload([row()]), now: at),
      isA<RemoteDeviceAuthorizationListV2>(),
    );
    expect(
      () => r.acceptReply(source: r.uri, response: payload([row()]), now: at),
      throwsA(error('remote_v2_outcome_unknown')),
    );
  });
}
