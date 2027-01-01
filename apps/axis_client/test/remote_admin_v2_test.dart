import 'dart:convert';

import 'package:axis_client/remote_admin_v2.dart';
import 'package:axis_client/remote_contract.dart';
import 'package:axis_client/remote_enrollment_v2.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

typedef Json = Map<String, dynamic>;
const now = 1730000000000;
const actor = 'remote-12345678-1234-4123-8123-123456789abc';
final token = base64Url.encode(List.generate(32, (i) => i)).replaceAll('=', '');
String sign(Object value) => Hmac(
  sha256,
  utf8.encode(token),
).convert(utf8.encode(value is String ? value : jsonEncode(value))).toString();
final ident = RemoteAdminV2Identity(
  runtimeId: sign('axis/runtime-identity/v1'),
  instanceId: 'b' * 64,
  journalId: 'c' * 64,
  port: 8788,
);
final scope = RemoteScope.fromJson({
  'runtimeId': ident.runtimeId,
  'journalId': ident.journalId,
  'tlsFingerprint': 'd' * 64,
  'endpoint': 'https://192.168.42.5:8789',
});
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
Matcher errorCode(String c) =>
    isA<RemoteTransportException>().having((v) => v.code, 'code', c);
Json proof(RemoteAdminV2Attempt a) => {
  'runtimeId': ident.runtimeId,
  'instanceId': ident.instanceId,
  'port': ident.port,
  'journalId': ident.journalId,
  'nonce': a.challenge,
  'proof': sign(
    [
      'axis/host-proof/v1',
      ident.runtimeId,
      ident.instanceId,
      '${ident.port}',
      a.challenge,
    ].join('\n'),
  ),
  'journalProof': sign(
    [
      'axis/journal-proof/v1',
      ident.runtimeId,
      ident.instanceId,
      '${ident.port}',
      a.challenge,
      ident.journalId,
    ].join('\n'),
  ),
};
RemoteAdminV2Attempt attempt(RemoteAdminV2Consent c) =>
    RemoteAdminV2Attempt(identity: ident, consent: c, confirmedAt: now);
RemoteAdminV2Consent prepare() => RemoteAdminV2Consent.prepare(confirmed: true);
RemoteAdminV2Request authorize(
  RemoteAdminV2Attempt a, {
  Json? h,
  Json? p,
  Uri? source,
  int time = now,
  String? credential,
}) => a.authorize(
  credential: credential ?? token,
  healthSource: a.healthUri,
  health: h ?? health,
  proofSource: source ?? a.proofUri,
  proof: p ?? proof(a),
  now: time,
);
Json active({Object? version = 2, RemoteScope? s}) => {
  'status': {
    'state': 'active',
    'interfaceName': 'enTest',
    'address': scope.host,
    'port': scope.port,
    'pairingVersion': version,
    'scope': (s ?? scope).toJson(),
  },
};
Json invitation({
  String mode = 'rotate',
  String? target = actor,
  int expiry = now + 300000,
  RemoteScope? s,
}) => {
  'invitation': {
    'v': 2,
    ...(s ?? scope).toJson(),
    'mode': mode,
    'target': target,
    'code': token,
    'expiresAt': expiry,
  },
};
void main() {
  test('renewal fixture requires exact capability, scope, current actor proof and explicit grant', () {
    final fixtureScope = RemoteScope.fromJson({
      ...scope.toJson(),
      'endpoint': 'https://127.0.0.1:8799',
    }, allowTestLoopback: true);
    RemoteAdminV2Consent consent() => RemoteAdminV2Consent.renewalGrant(
      actor: actor,
      fingerprint: 'e' * 64,
      scope: fixtureScope,
      expiresAt: now + 86400000,
      confirmed: true,
    );
    expect(
      () => RemoteAdminV2Consent.renewalGrant(
        actor: actor,
        fingerprint: 'e' * 64,
        scope: fixtureScope,
        expiresAt: now + 86400000,
      ),
      throwsA(errorCode('remote_v2_invalid_input')),
    );
    expect(
      () => authorize(attempt(consent())),
      throwsA(errorCode('remote_v2_unverified')),
    );
    final caps = {
      ...health,
      'capabilities': [
        ...health['capabilities'],
        'remote-credential-renewal-fixture-v1',
      ],
    };
    final r = authorize(attempt(consent()), h: caps);
    final body = r.takeBody(destination: r.uri, now: now);
    expect(
      body['proof'],
      sign([
        'axis/host-remote-control/v1',
        ident.runtimeId,
        ident.instanceId,
        ident.port,
        ident.journalId,
        body['nonce'],
        body['issuedAt'],
        'grant-renewal-v1',
        [
          actor,
          'e' * 64,
          fixtureScope.endpoint,
          fixtureScope.tlsFingerprint,
          fixtureScope.runtimeId,
          fixtureScope.journalId,
          true,
          now + 86400000,
        ],
      ]),
    );
    expect(
      () => r.acceptReply(
        source: r.uri,
        response: {
          'grant': {
            'v': 1,
            'actor': actor,
            'grantEpoch': 1,
            'expiresAt': now + 86400001,
          },
        },
        now: now,
      ),
      throwsA(errorCode('remote_v2_outcome_unknown')),
    );
    expect(
      () => RemoteInvitationV2.parse(
        jsonEncode(
          invitation(
            mode: 'enroll',
            target: null,
            s: fixtureScope,
          )['invitation'],
        ),
      ),
      throwsFormatException,
    );
  });
  test('renewal device rows reject duplicate actors and false grant state', () {
    final row = {
      'actor': actor,
      'name': 'Fixture phone',
      'keyFingerprint': 'e' * 64,
      'generation': 1,
      'credentialIssuedAt': now,
      'expiresAt': now + 86400000,
      'grantState': 'not_granted',
      'grantEpoch': null,
      'grantExpiresAt': null,
    };
    expect(
      RemoteRenewalDevice.parseList({
        'v': 1,
        'devices': [row],
      }).single.actor,
      actor,
    );
    for (final rows in [
      [row, row],
      [
        {...row, 'grantState': 'active'},
      ],
      [
        {...row, 'generation': 0},
      ],
      [
        {...row, 'expiresAt': now + 1},
      ],
    ]) {
      expect(
        () => RemoteRenewalDevice.parseList({'v': 1, 'devices': rows}),
        throwsA(errorCode('remote_v2_outcome_unknown')),
      );
    }
  });

  test('exact V2 actions share the original HMAC domain and strict binding; single use', () {
    final cases = [
      (prepare(), <Object?>[true, 2]),
      (
        RemoteAdminV2Consent.start(
          confirmed: true,
          interfaceName: 'enTest',
          address: scope.host,
          port: scope.port,
        ),
        <Object?>['enTest', scope.host, scope.port, true, 2],
      ),
      for (final m in RemoteAdminV2Mode.values)
        (
          RemoteAdminV2Consent.invite(
            confirmed: true,
            mode: m,
            target: m == RemoteAdminV2Mode.enroll ? null : actor,
            activeScope: scope,
          ),
          <Object?>[
            true,
            2,
            m.wire,
            m == RemoteAdminV2Mode.enroll ? null : actor,
          ],
        ),
    ];
    final seen = <String>{};
    for (final (c, binding) in cases) {
      final a = attempt(c);
      expect(a.healthUri.toString(), 'http://127.0.0.1:8788/api/health');
      expect(a.proofUri.queryParameters['challenge'], a.challenge);
      final r = authorize(a);
      expect(
        r.uri.toString(),
        'http://127.0.0.1:8788/api/host/remote/${c.action}',
      );
      expect(r.journalHeader, ident.journalId);
      final body = r.takeBody(destination: r.uri, now: now);
      expect(body.keys.toSet(), {
        'runtimeId',
        'instanceId',
        'port',
        'journalId',
        'nonce',
        'issuedAt',
        'action',
        'params',
        'proof',
      });
      expect(body['params'], c.params);
      expect(body['nonce'], matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(seen.add(body['nonce'] as String), isTrue);
      expect(
        body['proof'],
        sign([
          'axis/host-remote-control/v1',
          ident.runtimeId,
          ident.instanceId,
          ident.port,
          ident.journalId,
          body['nonce'],
          now,
          c.action,
          binding,
        ]),
      );
      expect(jsonEncode(body), isNot(contains(token)));
      expect(() => attempt(c), throwsA(errorCode('remote_v2_invalid_input')));
      expect(() => authorize(a), throwsA(errorCode('remote_v2_unverified')));
      expect(
        () => r.takeBody(destination: r.uri, now: now),
        throwsA(errorCode('remote_v2_unverified')),
      );
    }
  });
  test('old host, missing/duplicate capability, forged proof, stale confirmation and changed identity deny without body', () {
    for (final caps in [
      ['host-proof-v1', 'journal-proof-v1', 'remote-control-v1'],
      ['remote-control-v2'],
      [
        'host-proof-v1',
        'journal-proof-v1',
        'remote-control-v1',
        'remote-control-v2',
        'remote-control-v2',
      ],
    ]) {
      final a = attempt(prepare());
      expect(
        () => authorize(a, h: {...health, 'capabilities': caps}),
        throwsA(errorCode('remote_v2_unverified')),
      );
      expect(() => authorize(a), throwsA(errorCode('remote_v2_unverified')));
    }
    for (final changed in [
      {'runtimeId': 'e' * 64},
      {'instanceId': 'e' * 64},
      {'journalId': 'e' * 64},
      {'port': 8789},
      {'nonce': 'e' * 64},
      {'proof': 'e' * 64},
      {'journalProof': 'e' * 64},
      {'port': 8788.0},
      {'extra': true},
    ]) {
      final a = attempt(prepare());
      expect(
        () => authorize(a, p: {...proof(a), ...changed}),
        throwsA(errorCode('remote_v2_unverified')),
      );
    }
    for (final time in [now - 1, now + 30000]) {
      final a = attempt(prepare());
      expect(
        () => authorize(a, time: time),
        throwsA(errorCode('remote_v2_unverified')),
      );
    }
    final a = attempt(prepare());
    expect(
      () => authorize(
        a,
        source: Uri.parse('http://127.0.0.1:8789/api/host/identity'),
      ),
      throwsA(errorCode('remote_v2_unverified')),
    );
    final b = attempt(prepare());
    expect(
      () => authorize(b, credential: 'a' * 43),
      throwsA(errorCode('remote_v2_unverified')),
    );
    final c = attempt(prepare()), r = authorize(c);
    expect(
      () => r.takeBody(
        destination: Uri.parse(
          'http://127.0.0.1:8789/api/host/remote/prepare-v2',
        ),
        now: now,
      ),
      throwsA(errorCode('remote_v2_unverified')),
    );
    expect(
      () => r.takeBody(destination: r.uri, now: now + 30000),
      throwsA(errorCode('remote_v2_unverified')),
    );
  });
  test('explicit confirmation prohibits invalid route parameters and misleading target', () {
    expect(
      () => RemoteAdminV2Consent.prepare(confirmed: false),
      throwsA(errorCode('remote_v2_invalid_input')),
    );
    for (final address in [
      '127.0.0.1',
      '192.168.042.5',
      '192.168.42.5/path',
      '8.8.8.8',
    ]) {
      expect(
        () => RemoteAdminV2Consent.start(
          confirmed: true,
          interfaceName: 'enTest',
          address: address,
          port: 8789,
        ),
        throwsA(errorCode('remote_v2_invalid_input')),
      );
    }
    for (final (mode, target) in [
      (RemoteAdminV2Mode.enroll, actor),
      (RemoteAdminV2Mode.rotate, null),
      (RemoteAdminV2Mode.bindLegacy, 'host-admin'),
    ]) {
      expect(
        () => RemoteAdminV2Consent.invite(
          confirmed: true,
          mode: mode,
          target: target,
          activeScope: scope,
        ),
        throwsA(errorCode('remote_v2_invalid_input')),
      );
    }
    final foreign = RemoteScope.fromJson({
      ...scope.toJson(),
      'journalId': 'f' * 64,
    });
    expect(
      () => attempt(
        RemoteAdminV2Consent.invite(
          confirmed: true,
          mode: RemoteAdminV2Mode.rotate,
          target: actor,
          activeScope: foreign,
        ),
      ),
      throwsA(errorCode('remote_v2_invalid_input')),
    );
  });
  test('prepare result exact; no automatic or v1 fallback; unknown reply consumes attempt', () {
    RemoteAdminV2Request request() {
      final r = authorize(attempt(prepare()));
      r.takeBody(destination: r.uri, now: now);
      return r;
    }

    final r = request();
    expect(
      r.acceptReply(
        source: r.uri,
        response: {
          'preparation': {'prepared': true, 'pairingVersion': 2},
        },
        now: now,
      ),
      isA<RemoteAdminV2Prepared>(),
    );
    for (final bad in [
      {
        'preparation': {'prepared': true, 'pairingVersion': 1},
      },
      {
        'preparation': {'prepared': true, 'pairingVersion': 2.0},
      },
      {
        'preparation': {'prepared': true, 'pairingVersion': 2, 'backup': token},
      },
      {
        'preparation': {'prepared': false, 'pairingVersion': 2},
      },
    ]) {
      final r = request();
      expect(
        () => r.acceptReply(source: r.uri, response: bad, now: now),
        throwsA(errorCode('remote_v2_outcome_unknown')),
      );
      expect(
        () => r.acceptReply(
          source: r.uri,
          response: {
            'preparation': {'prepared': true, 'pairingVersion': 2},
          },
          now: now,
        ),
        throwsA(errorCode('remote_v2_outcome_unknown')),
      );
    }
  });
  test('only exact V2 active status and selected start scope are accepted', () {
    expect(RemoteAdminV2Active.parse(active(), ident).scope, scope);
    final foreign = RemoteScope.fromJson({
      ...scope.toJson(),
      'runtimeId': 'f' * 64,
    });
    for (final data in [
      active(version: 1),
      active(version: 2.0),
      active(s: foreign),
      {
        'status': {'state': 'closed', 'reason': 'stopped'},
      },
    ]) {
      expect(
        () => RemoteAdminV2Active.parse(data, ident),
        throwsA(errorCode('remote_v2_outcome_unknown')),
      );
    }
    final c = RemoteAdminV2Consent.start(
      confirmed: true,
      interfaceName: 'enOther',
      address: scope.host,
      port: scope.port,
    );
    final r = authorize(attempt(c));
    r.takeBody(destination: r.uri, now: now);
    expect(
      () => r.acceptReply(source: r.uri, response: active(), now: now),
      throwsA(errorCode('remote_v2_outcome_unknown')),
    );
  });
  test('invite response binds exact V2 scope, mode, target, and freshness', () {
    RemoteAdminV2Request request() {
      final r = authorize(
        attempt(
          RemoteAdminV2Consent.invite(
            confirmed: true,
            mode: RemoteAdminV2Mode.rotate,
            target: actor,
            activeScope: scope,
          ),
        ),
      );
      r.takeBody(destination: r.uri, now: now);
      return r;
    }

    final r = request();
    final reply = r.acceptReply(
      source: r.uri,
      response: invitation(),
      now: now,
    ) as RemoteInvitationV2;
    expect(reply.target, actor);
    expect(reply.scope, scope);
    final other = RemoteScope.fromJson({
      ...scope.toJson(),
      'tlsFingerprint': 'f' * 64,
    });
    for (final bad in [
      invitation(mode: 'enroll', target: null),
      invitation(target: 'remote-12345678-1234-4123-8123-123456789abd'),
      invitation(expiry: now),
      invitation(expiry: now + 300001),
      invitation(s: other),
    ]) {
      final r = request();
      expect(
        () => r.acceptReply(source: r.uri, response: bad, now: now),
        throwsA(errorCode('remote_v2_outcome_unknown')),
      );
    }
  });
}
