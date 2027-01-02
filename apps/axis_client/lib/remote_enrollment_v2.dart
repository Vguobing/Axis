// Isolated ADR0010 contract. No network, platform channel, Keychain, UI or
// automatic fallback. Only future trusted native transport may attest that a
// response came from the exact pinned connection. These objects do not verify
// TLS or P-256 signatures themselves.
import 'dart:convert';

import 'remote_contract.dart';
import 'remote_credentials.dart' show RemoteCredentialRecord;
import 'remote_invitation_v2.dart';

export 'remote_invitation_v2.dart' show RemoteInvitationV2;

/// Trusted caller supplies the scope of the actual native pinned connection,
/// not the unverified QR scope or a raw certificate-discovery response. Public
/// health and identity must be fetched over that connection with no secrets.
/// The eventual wire must invalidate this object on connection close/change.
final class RemoteVerifiedV2 {
  factory RemoteVerifiedV2.fromPinnedResponses({
    required RemoteScope nativeVerifiedScope,
    required String health,
    required String identity,
  }) {
    final h = RemoteV2WireValues.decode(health),
        i = RemoteV2WireValues.decode(identity);
    final capabilities = h['capabilities'];
    final base =
        capabilities is List &&
        (capabilities.length == 2 || capabilities.length == 3) &&
        capabilities[0] == 'history-v1' &&
        capabilities[1] == 'enrollment-v2';
    final renewal =
        base &&
        capabilities.length == 3 &&
        capabilities[2] == 'credential-renewal-v1';
    if (!RemoteV2WireValues.keys(h, {'ok', 'transport', 'capabilities'}) ||
        h['ok'] != true ||
        h['transport'] != 'synthetic-remote-tls-v2' ||
        !base ||
        (capabilities.length != 2 && !renewal) ||
        !RemoteV2WireValues.keys(i, {
          'runtimeId',
          'journalId',
          'tlsFingerprint',
        }) ||
        i['runtimeId'] != nativeVerifiedScope.runtimeId ||
        i['journalId'] != nativeVerifiedScope.journalId ||
        i['tlsFingerprint'] != nativeVerifiedScope.tlsFingerprint) {
      RemoteV2WireValues.invalid();
    }
    return RemoteVerifiedV2._(nativeVerifiedScope, renewal);
  }
  const RemoteVerifiedV2._(this.scope, this.renewalCapable);
  final RemoteScope scope;
  final bool renewalCapable;
}

/// Exact observation of the isolated credential-only loopback fixture.
/// The trusted caller must supply responses from an already verified pinned
/// transport. This parses public metadata only: no actor, credential, actual
/// permission, proof or dispatch. Its distinct type cannot be passed as a
/// RemoteVerifiedV2 or used by the ordinary enrollment/workbench routes.
final class RemoteCredentialOnlyV2FixtureObservation {
  factory RemoteCredentialOnlyV2FixtureObservation.fromPinnedResponses({
    required RemoteScope nativeVerifiedScope,
    required int healthStatus,
    required String health,
    required int identityStatus,
    required String identity,
  }) {
    final h = RemoteV2WireValues.decode(health),
        i = RemoteV2WireValues.decode(identity);
    final capabilities = h['capabilities'];
    if (healthStatus != 200 ||
        identityStatus != 200 ||
        nativeVerifiedScope.host != '127.0.0.1' ||
        !RemoteV2WireValues.keys(h, {'ok', 'transport', 'capabilities'}) ||
        h['ok'] != true ||
        h['transport'] != 'synthetic-remote-tls-v2' ||
        capabilities is! List ||
        capabilities.length != 3 ||
        capabilities[0] != 'enrollment-v2' ||
        capabilities[1] != 'credential-renewal-v1' ||
        capabilities[2] != 'credential-only-v1' ||
        !RemoteV2WireValues.keys(i, {
          'runtimeId',
          'journalId',
          'tlsFingerprint',
        }) ||
        i['runtimeId'] != nativeVerifiedScope.runtimeId ||
        i['journalId'] != nativeVerifiedScope.journalId ||
        i['tlsFingerprint'] != nativeVerifiedScope.tlsFingerprint) {
      RemoteV2WireValues.invalid();
    }
    return RemoteCredentialOnlyV2FixtureObservation._(nativeVerifiedScope);
  }
  const RemoteCredentialOnlyV2FixtureObservation._(this.scope);
  final RemoteScope scope;
  bool get enrollmentAdvertised => true;
  bool get renewalAdvertised => true;
  bool get historyAdvertised => false;
}

final class RemoteCredentialV2 {
  factory RemoteCredentialV2.parse(
    String raw, {
    required RemoteVerifiedV2 verified,
    required String nativePublicKey,
    required int now,
  }) {
    final d = RemoteV2WireValues.decode(raw);
    if (!RemoteV2WireValues.keys(d, {
          'version',
          ...RemoteV2WireValues.scopeKeys,
          'actorId',
          'role',
          'deviceCreatedAt',
          'credentialIssuedAt',
          'expiresAt',
          'installationFingerprint',
          'token',
        }) ||
        d['version'] is! int ||
        d['version'] != 2 ||
        d['role'] != 'approver' ||
        !RemoteV2WireValues.matches(RemoteV2WireValues.actor, d['actorId']) ||
        !RemoteV2WireValues.matches(
          RemoteV2WireValues.hex,
          d['installationFingerprint'],
        ) ||
        d['installationFingerprint'] !=
            RemoteV2WireValues.fingerprint(nativePublicKey) ||
        RemoteV2WireValues.scope(d) != verified.scope ||
        !RemoteV2WireValues.time(d['deviceCreatedAt']) ||
        !RemoteV2WireValues.time(d['credentialIssuedAt']) ||
        d['expiresAt'] is! int) {
      RemoteV2WireValues.invalid();
    }
    RemoteV2WireValues.bytes(d['token'], 32);
    final r = RemoteCredentialV2._(
      verified.scope,
      d['actorId'] as String,
      d['installationFingerprint'] as String,
      d['deviceCreatedAt'] as int,
      d['credentialIssuedAt'] as int,
      d['expiresAt'] as int,
      d['token'] as String,
    );
    if (!r.isLiveAt(now)) RemoteV2WireValues.invalid();
    return r;
  }
  const RemoteCredentialV2._(
    this.scope,
    this.actorId,
    this.installationFingerprint,
    this.deviceCreatedAt,
    this.credentialIssuedAt,
    this.expiresAt,
    this.token,
  );
  final RemoteScope scope;
  final String actorId, installationFingerprint, token;
  final int deviceCreatedAt, credentialIssuedAt, expiresAt;
  bool isLiveAt(int now) =>
      RemoteV2WireValues.time(now) &&
      RemoteV2WireValues.time(deviceCreatedAt) &&
      RemoteV2WireValues.time(credentialIssuedAt) &&
      deviceCreatedAt <= credentialIssuedAt &&
      credentialIssuedAt <= now &&
      expiresAt > now &&
      expiresAt - credentialIssuedAt == RemoteV2WireValues.ttl;
  Map<String, dynamic> toJson() => {
    'version': 2,
    ...scope.toJson(),
    'actorId': actorId,
    'role': 'approver',
    'deviceCreatedAt': deviceCreatedAt,
    'credentialIssuedAt': credentialIssuedAt,
    'expiresAt': expiresAt,
    'installationFingerprint': installationFingerprint,
    'token': token,
  };
}

final class RemoteV2EnrollmentRequest {
  const RemoteV2EnrollmentRequest._(
    this.path,
    this.journalId,
    this.body,
    this.legacyBearer,
  );
  final String path, journalId, body;
  final String? legacyBearer;
}

/// Single local attempt, explicit confirmation. A malformed/lost reply leaves
/// the outcome unknown; discard this object. Do not automatically issue a
/// fresh QR, send again, or downgrade. Native signer owns proof validity.
final class RemoteV2EnrollmentAttempt {
  RemoteV2EnrollmentAttempt({
    required this.invitation,
    required this.verified,
    required this.name,
    required this.publicKey,
    required this.signature,
    required bool confirmed,
    RemoteCredentialRecord? legacy,
    RemoteCredentialV2? prior,
  }) : _legacy = legacy,
       _prior = prior {
    if (!confirmed ||
        invitation.scope != verified.scope ||
        !RemoteV2WireValues.name(name)) {
      RemoteV2WireValues.invalid();
    }
    RemoteV2WireValues.fingerprint(publicKey);
    RemoteV2WireValues.bytes(signature, 64);
    if (invitation.mode == 'bind-legacy') {
      if (legacy == null ||
          prior != null ||
          legacy.scope != verified.scope ||
          legacy.actorId != invitation.target) {
        RemoteV2WireValues.invalid();
      }
    } else if (legacy != null ||
        (invitation.mode == 'enroll' && prior != null)) {
      RemoteV2WireValues.invalid();
    }
    if (prior != null &&
        (prior.actorId != invitation.target ||
            prior.scope.runtimeId != verified.scope.runtimeId ||
            prior.scope.journalId != verified.scope.journalId ||
            prior.installationFingerprint !=
                RemoteV2WireValues.fingerprint(publicKey))) {
      RemoteV2WireValues.invalid();
    }
  }
  final RemoteInvitationV2 invitation;
  final RemoteVerifiedV2 verified;
  final String name, publicKey, signature;
  final RemoteCredentialRecord? _legacy;
  final RemoteCredentialV2? _prior;
  int? _sentAt;
  bool _resolved = false;
  RemoteV2EnrollmentRequest takeRequest({
    required RemoteVerifiedV2 current,
    required int now,
  }) {
    if (_sentAt != null ||
        !identical(current, verified) ||
        !invitation.isLiveAt(now) ||
        (_legacy != null && !_legacy.isLiveAt(now))) {
      RemoteV2WireValues.invalid();
    }
    _sentAt = now;
    return RemoteV2EnrollmentRequest._(
      invitation.mode == 'bind-legacy'
          ? '/api/remote/bind-legacy-v2'
          : '/api/remote/pair-v2',
      current.scope.journalId,
      jsonEncode({
        'invitation': invitation.toJson(),
        'publicKey': publicKey,
        'signature': signature,
        'name': name,
      }),
      _legacy?.token,
    );
  }

  RemoteCredentialV2 acceptReply({
    required RemoteVerifiedV2 current,
    required int status,
    required String raw,
    required int now,
  }) {
    if (_sentAt == null || _resolved) RemoteV2WireValues.invalid();
    _resolved = true;
    if (!identical(current, verified) ||
        status != 201 ||
        !RemoteV2WireValues.time(now) ||
        now < _sentAt!) {
      RemoteV2WireValues.invalid();
    }
    final d = RemoteV2WireValues.decode(raw);
    if (!RemoteV2WireValues.keys(d, {
          'device',
          'token',
          'credentialIssuedAt',
        }) ||
        !RemoteV2WireValues.time(d['credentialIssuedAt'])) {
      RemoteV2WireValues.invalid();
    }
    final device = d['device'];
    if (!RemoteV2WireValues.keys(device, {
          'id',
          'name',
          'role',
          'createdAt',
          'expiresAt',
          'revokedAt',
        }) ||
        !RemoteV2WireValues.matches(RemoteV2WireValues.actor, device['id']) ||
        device['name'] != name ||
        device['role'] != 'approver' ||
        device['revokedAt'] != null ||
        !RemoteV2WireValues.time(device['createdAt']) ||
        device['expiresAt'] is! int) {
      RemoteV2WireValues.invalid();
    }
    RemoteV2WireValues.bytes(d['token'], 32);
    final issued = d['credentialIssuedAt'] as int,
        created = device['createdAt'] as int;
    if (issued >= invitation.expiresAt ||
        invitation.expiresAt - issued > 300000 ||
        (invitation.mode == 'enroll'
            ? created != issued
            : device['id'] != invitation.target) ||
        (_legacy != null &&
            (created != _legacy.createdAt || d['token'] == _legacy.token)) ||
        (_prior != null &&
            (created != _prior.deviceCreatedAt ||
                issued < _prior.credentialIssuedAt ||
                d['token'] == _prior.token))) {
      RemoteV2WireValues.invalid();
    }
    final r = RemoteCredentialV2._(
      verified.scope,
      device['id'] as String,
      RemoteV2WireValues.fingerprint(publicKey),
      created,
      issued,
      device['expiresAt'] as int,
      d['token'] as String,
    );
    if (!r.isLiveAt(now)) RemoteV2WireValues.invalid();
    return r;
  }
}
