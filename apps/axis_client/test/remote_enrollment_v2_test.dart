import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:axis_client/remote_contract.dart';
import 'package:axis_client/remote_credentials.dart';
import 'package:axis_client/remote_enrollment_v2.dart';

const at = 1800000000000;
const actor = 'remote-00000000-0000-4000-8000-000000000001';
const otherActor = 'remote-00000000-0000-4000-8000-000000000002';
const key =
    'BGsX0fLhLEJH-Lzm5WOkQPJ3A32BLeszoPShOUXYmMKWT-NC4v4af5uO5-tKfA-eFivOM1drMV7Oy7ZAaDe_UfU';
const fingerprint =
    '698bea63dc44a344663ff1429aea10842df27b6b991ef25866b2c6c02cdcc5be';
const name = 'iPhone 15 Pro Max · 星轨 😀';
String secret(int n, [int bytes = 32]) =>
    base64Url.encode(List<int>.filled(bytes, n)).replaceAll('=', '');
final scope = RemoteScope.fromJson({
  'endpoint': 'https://192.168.1.2:8044',
  'tlsFingerprint': 'a' * 64,
  'runtimeId': 'b' * 64,
  'journalId': 'c' * 64,
});
final health = jsonEncode({
  'ok': true,
  'transport': 'synthetic-remote-tls-v2',
  'capabilities': ['history-v1', 'enrollment-v2'],
});
final identity = jsonEncode({
  'runtimeId': scope.runtimeId,
  'journalId': scope.journalId,
  'tlsFingerprint': scope.tlsFingerprint,
});
RemoteVerifiedV2 verify({String? h, String? i, RemoteScope? s}) =>
    RemoteVerifiedV2.fromPinnedResponses(
      nativeVerifiedScope: s ?? scope,
      health: h ?? health,
      identity: i ?? identity,
    );
Map<String, dynamic> inviteJson([String mode = 'enroll']) => {
  'v': 2,
  ...scope.toJson(),
  'mode': mode,
  'target': mode == 'enroll' ? null : actor,
  'code': secret(0),
  'expiresAt': at + 300000,
};
RemoteInvitationV2 invite([String mode = 'enroll']) =>
    RemoteInvitationV2.parse(jsonEncode(inviteJson(mode)));
Map<String, dynamic> response({
  int created = at,
  int issued = at,
  String id = actor,
  int token = 1,
}) => {
  'device': {
    'id': id,
    'name': name,
    'role': 'approver',
    'createdAt': created,
    'expiresAt': issued + 86400000,
    'revokedAt': null,
  },
  'token': secret(token),
  'credentialIssuedAt': issued,
};
RemoteCredentialRecord legacy() => RemoteCredentialRecord.fromJson({
  'version': 1,
  ...scope.toJson(),
  'actorId': actor,
  'role': 'approver',
  'createdAt': at - 1000,
  'expiresAt': at - 1000 + 86400000,
  'token': secret(3),
}, now: at);
RemoteV2EnrollmentAttempt attempt(
  RemoteVerifiedV2 v, {
  String mode = 'enroll',
  bool confirmed = true,
  RemoteCredentialRecord? old,
  RemoteCredentialV2? prior,
  RemoteInvitationV2? invitation,
}) => RemoteV2EnrollmentAttempt(
  invitation: invitation ?? invite(mode),
  verified: v,
  name: name,
  publicKey: key,
  signature: secret(1, 64),
  confirmed: confirmed,
  legacy: old,
  prior: prior,
);
void main() {
  test(
    'credential-only fixture observation is exact and never ordinary authority',
    () {
      final loopback = RemoteScope.fromJson({
        ...scope.toJson(),
        'endpoint': 'https://127.0.0.1:8044',
      }, allowTestLoopback: true);
      const profile = [
        'enrollment-v2',
        'credential-renewal-v1',
        'credential-only-v1',
      ];
      final info = <String, dynamic>{
        'ok': true,
        'transport': 'synthetic-remote-tls-v2',
        'capabilities': profile,
      };
      RemoteCredentialOnlyV2FixtureObservation observe({
        String? h,
        String? i,
        int hStatus = 200,
        int iStatus = 200,
        RemoteScope? s,
      }) => RemoteCredentialOnlyV2FixtureObservation.fromPinnedResponses(
        nativeVerifiedScope: s ?? loopback,
        healthStatus: hStatus,
        health: h ?? jsonEncode(info),
        identityStatus: iStatus,
        identity: i ?? identity,
      );
      expect(
        () => verify(h: jsonEncode(info), s: loopback),
        throwsFormatException,
      );
      final observed = observe();
      expect(observed.scope, loopback);
      expect(observed.enrollmentAdvertised, isTrue);
      expect(observed.renewalAdvertised, isTrue);
      expect(observed.historyAdvertised, isFalse);
      expect(observed, isNot(isA<RemoteVerifiedV2>()));
      for (final bad in [
        ['history-v1', 'enrollment-v2', 'credential-renewal-v1'],
        ['history-v1', ...profile],
        ['credential-renewal-v1', 'enrollment-v2', 'credential-only-v1'],
        ['enrollment-v2', 'credential-renewal-v1'],
        [...profile, 'unknown'],
        ['enrollment-v2', 'enrollment-v2', 'credential-only-v1'],
        ['enrollment-v2', 'credential-renewal-v1', 1],
      ]) {
        expect(
          () => observe(h: jsonEncode({...info, 'capabilities': bad})),
          throwsFormatException,
        );
      }
      for (final bad in [
        jsonEncode({...info, 'ok': 1}),
        jsonEncode({...info, 'transport': 'synthetic-remote-tls-v1'}),
        jsonEncode({...info, 'token': 'never'}),
        jsonEncode(info).replaceFirst('"ok":true', '"ok":true,"ok":true'),
        jsonEncode(info)
            .replaceFirst('"capabilities"', '"capabilities":[],"capabilities"'),
      ]) {
        expect(() => observe(h: bad), throwsFormatException);
      }
      expect(() => observe(s: scope), throwsFormatException);
      expect(() => observe(hStatus: 201), throwsFormatException);
      expect(() => observe(iStatus: 403), throwsFormatException);
      for (final bad in [
        identity.replaceFirst(loopback.journalId, 'd' * 64),
        identity.replaceFirst(loopback.tlsFingerprint, 'd' * 64),
        identity.replaceFirst(loopback.runtimeId, 'd' * 64),
        jsonEncode({...jsonDecode(identity), 'extra': true}),
      ]) {
        expect(() => observe(i: bad), throwsFormatException);
      }
    },
  );

  test('Node fixed P-256 vector: identical transcript digest and installation fingerprint', () {
    // Node enrollmentTranscript with generator point for synthetic scalar=1.
    expect(
      sha256.convert(invite().transcript(key, name)).toString(),
      '0cf07f58f577436a8ef1a26ab8b5e56b57750a6b2bed808d3859e238dfaf8183',
    );
    final v = verify(), a = attempt(v);
    final req = a.takeRequest(current: v, now: at);
    expect(req.path, '/api/remote/pair-v2');
    expect(req.journalId, scope.journalId);
    expect(req.legacyBearer, isNull);
    expect(jsonDecode(req.body)['invitation'], inviteJson());
    final r = a.acceptReply(
      current: v,
      status: 201,
      raw: jsonEncode(response()),
      now: at,
    );
    expect(r.installationFingerprint, fingerprint);
    expect(r.deviceCreatedAt, r.credentialIssuedAt);
    expect(
      RemoteCredentialV2.parse(
        jsonEncode(r.toJson()),
        verified: v,
        nativePublicKey: key,
        now: at,
      ).actorId,
      actor,
    );
  });
  test('strict invitation shape, duplicate decoded keys, modes, v1 and canonical data', () {
    for (final bad in [
      jsonEncode({...inviteJson(), 'v': 1}),
      jsonEncode({...inviteJson(), 'v': 2.0}),
      jsonEncode({...inviteJson(), 'target': actor}),
      jsonEncode({...inviteJson('rotate'), 'target': null}),
      jsonEncode({
        ...inviteJson('rotate'),
        'target': actor.replaceFirst('4000', '1000'),
      }),
      jsonEncode({...inviteJson(), 'code': '${secret(0)}='}),
      jsonEncode({...inviteJson(), 'endpoint': 'https://192.168.001.2:8044'}),
      jsonEncode({...inviteJson(), 'unknown': true}),
      jsonEncode(inviteJson()).replaceFirst('"v":2', '"v":1,"v":2'),
      jsonEncode(inviteJson()).replaceFirst('"v":2', '"\\u0076":1,"v":2'),
      '${jsonEncode(inviteJson())} ',
    ]) {
      expect(() => RemoteInvitationV2.parse(bad), throwsFormatException);
    }
  });
  test(
    'health and identity must prove exact v2 capability over pinned scope',
    () {
      for (final bad in [
        health.replaceFirst('tls-v2', 'tls-v1'),
        health.replaceFirst('"enrollment-v2"', '"future"'),
        health.replaceFirst(
          '"history-v1","enrollment-v2"',
          '"enrollment-v2","enrollment-v2"',
        ),
        health.replaceFirst('"ok":true', '"ok":false,"ok":true'),
        '{"ok":true,"transport":"synthetic-remote-tls-v2"}',
      ]) {
        expect(() => verify(h: bad), throwsFormatException);
      }
      expect(
        () => verify(i: identity.replaceFirst(scope.runtimeId, 'd' * 64)),
        throwsFormatException,
      );
      expect(
        () => verify(i: identity.replaceFirst(scope.tlsFingerprint, 'd' * 64)),
        throwsFormatException,
      );
      final v = verify();
      expect(v.renewalCapable, isFalse);
      final newHost = health.replaceFirst(
        '"enrollment-v2"',
        '"enrollment-v2","credential-renewal-v1"',
      );
      expect(verify(h: newHost).renewalCapable, isTrue);
      expect(
        () => verify(
          h: newHost.replaceFirst('"credential-renewal-v1"', '"unknown"'),
        ),
        throwsFormatException,
      );
      expect(
        () => verify(
          h: newHost.replaceFirst(
            '"credential-renewal-v1"',
            '"credential-renewal-v1","unknown"',
          ),
        ),
        throwsFormatException,
      );
      expect(() => attempt(v, confirmed: false), throwsFormatException);
      expect(
        () => attempt(v).takeRequest(current: verify(), now: at),
        throwsFormatException,
      );
      final changed = RemoteScope.fromJson({
        ...scope.toJson(),
        'endpoint': 'https://192.168.1.3:8044',
      });
      expect(() => attempt(verify(s: changed)), throwsFormatException);
      expect(
        () => attempt(v).takeRequest(current: v, now: at + 300000),
        throwsFormatException,
      );
      expect(
        () => attempt(v).takeRequest(current: v, now: at - 1),
        throwsFormatException,
      );
    },
  );
  test('single attempt rejects lost/malformed replies, never auto re-pair or downgrade', () {
    final v = verify(), a = attempt(v);
    a.takeRequest(current: v, now: at);
    expect(() => a.takeRequest(current: v, now: at), throwsFormatException);
    expect(
      () => a.acceptReply(current: v, status: 500, raw: '{}', now: at),
      throwsFormatException,
    );
    expect(
      () => a.acceptReply(
        current: v,
        status: 201,
        raw: jsonEncode(response()),
        now: at,
      ),
      throwsFormatException,
    );
    for (final bad in [
      jsonEncode(
        response(),
      ).replaceFirst('"role":"approver"', '"role":"admin","role":"approver"'),
      jsonEncode({...response(), 'unexpected': true}),
      jsonEncode({...response(), 'credentialIssuedAt': at + 1}),
      jsonEncode(response(created: at - 1)),
      jsonEncode({
        ...response(),
        'device': {...response()['device'] as Map, 'revokedAt': at},
      }),
      jsonEncode({
        ...response(),
        'device': {...response()['device'] as Map, 'expiresAt': at + 1},
      }),
    ]) {
      final b = attempt(v)..takeRequest(current: v, now: at);
      expect(
        () => b.acceptReply(current: v, status: 201, raw: bad, now: at),
        throwsFormatException,
      );
    }
  });
  test('rotation preserves actor creation, separate issuance and same scope native proof', () {
    final v = verify(), a = attempt(v)..takeRequest(current: v, now: at);
    final original = a.acceptReply(
      current: v,
      status: 201,
      raw: jsonEncode(response()),
      now: at,
    );
    final b = attempt(v, mode: 'rotate', prior: original)
      ..takeRequest(current: v, now: at + 1000);
    final renewed = b.acceptReply(
      current: v,
      status: 201,
      raw: jsonEncode(response(created: at, issued: at + 1000, token: 2)),
      now: at + 1000,
    );
    expect(renewed.actorId, original.actorId);
    expect(renewed.deviceCreatedAt, at);
    expect(renewed.credentialIssuedAt, at + 1000);
    expect(renewed.expiresAt, at + 1000 + 86400000);
    final r = jsonEncode(renewed.toJson());
    expect(
      RemoteCredentialV2.parse(
        r,
        verified: v,
        nativePublicKey: key,
        now: at + 1001,
      ).actorId,
      actor,
    );
    expect(
      () => RemoteCredentialV2.parse(
        r,
        verified: v,
        nativePublicKey: key,
        now: renewed.expiresAt,
      ),
      throwsFormatException,
    );
    expect(
      () => RemoteCredentialV2.parse(
        r.replaceFirst(fingerprint, 'd' * 64),
        verified: v,
        nativePublicKey: key,
        now: at + 1001,
      ),
      throwsFormatException,
    );
    for (final data in [
      response(created: at, issued: at + 1000, id: otherActor, token: 2),
      response(created: at + 1, issued: at + 1000, token: 2),
      response(created: at, issued: at + 1000, token: 1),
    ]) {
      final c = attempt(v, mode: 'rotate', prior: original)
        ..takeRequest(current: v, now: at + 1000);
      expect(
        () => c.acceptReply(
          current: v,
          status: 201,
          raw: jsonEncode(data),
          now: at + 1000,
        ),
        throwsFormatException,
      );
    }
  });
  test('legacy bind separately carries exact previous bearer; other paths never do', () {
    final v = verify(), l = legacy();
    expect(() => attempt(v, old: l), throwsFormatException);
    expect(() => attempt(v, mode: 'bind-legacy'), throwsFormatException);
    final b = attempt(v, mode: 'bind-legacy', old: l);
    final req = b.takeRequest(current: v, now: at);
    expect(req.path, '/api/remote/bind-legacy-v2');
    expect(req.legacyBearer, l.token);
    expect(req.body, isNot(contains(l.token)));
    final out = b.acceptReply(
      current: v,
      status: 201,
      raw: jsonEncode(response(created: l.createdAt)),
      now: at,
    );
    expect(out.actorId, l.actorId);
    expect(out.deviceCreatedAt, l.createdAt);
    expect(out.credentialIssuedAt, at);
  });
}
