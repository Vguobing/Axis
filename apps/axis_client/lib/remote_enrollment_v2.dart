// Isolated ADR0010 contract. No network, platform channel, Keychain, UI or
// automatic fallback. Only future trusted native transport may attest that a
// response came from the exact pinned connection. These objects do not verify
// TLS or P-256 signatures themselves.
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'remote_contract.dart';
import 'remote_credentials.dart' show RemoteCredentialRecord;

const _ttl = 86400000;
const _maxTime = 9007199254740991 - _ttl;
const _scopeKeys = {'endpoint', 'tlsFingerprint', 'runtimeId', 'journalId'};
final _actor = RegExp(
  r'remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}',
);
final _hex = RegExp(r'[0-9a-f]{64}');
final _b64 = RegExp(r'[A-Za-z0-9_-]+');
Never _invalid() => throw const FormatException('Invalid v2 enrollment');
bool _matches(RegExp p, Object? s) =>
    s is String && p.matchAsPrefix(s)?.end == s.length;
bool _time(Object? s) => s is int && s >= 0 && s <= _maxTime;
bool _keys(Object? s, Set<String> keys) =>
    s is Map && s.length == keys.length && s.keys.every(keys.contains);
List<int> _bytes(Object? s, int n) {
  if (!_matches(_b64, s) || (s as String).length != (n * 8 + 5) ~/ 6) {
    _invalid();
  }
  try {
    final bytes = base64Url.decode(base64Url.normalize(s));
    if (bytes.length == n && base64Url.encode(bytes).replaceAll('=', '') == s) {
      return bytes;
    }
  } catch (_) {}
  _invalid();
}

bool _wellFormed(String s) {
  final units = s.codeUnits;
  for (var i = 0; i < units.length; i++) {
    if (units[i] >= 0xd800 && units[i] <= 0xdbff) {
      if (++i >= units.length || units[i] < 0xdc00 || units[i] > 0xdfff) {
        return false;
      }
    } else if (units[i] >= 0xdc00 && units[i] <= 0xdfff) {
      return false;
    }
  }
  return true;
}

bool _name(Object? s) =>
    s is String &&
    s.length <= 64 &&
    s.trim().isNotEmpty &&
    _wellFormed(s) &&
    !RegExp(r'[\x00-\x1f\x7f]').hasMatch(s);
Map<String, dynamic> _decode(String raw) {
  // Server uses compact JSON.stringify. Roundtrip rejects duplicate decoded
  // keys, ambiguous number/string representations and trailing whitespace.
  if (raw.length > 16384 || !_wellFormed(raw)) _invalid();
  try {
    final data = jsonDecode(raw);
    if (data is Map<String, dynamic> && jsonEncode(data) == raw) return data;
  } catch (_) {}
  _invalid();
}

RemoteScope _scope(Map<String, dynamic> data) =>
    RemoteScope.fromJson({for (final k in _scopeKeys) k: data[k]});
String _fingerprint(String publicKey) {
  final bytes = _bytes(publicKey, 65);
  if (bytes.first != 4) _invalid();
  // Native proof adapter must validate the actual curve point.
  return sha256.convert(bytes).toString();
}

final class RemoteInvitationV2 {
  factory RemoteInvitationV2.parse(String raw) {
    final data = _decode(raw);
    if (!_keys(data, {
          'v',
          ..._scopeKeys,
          'mode',
          'target',
          'code',
          'expiresAt',
        }) ||
        data['v'] is! int ||
        data['v'] != 2 ||
        !_time(data['expiresAt'])) {
      _invalid();
    }
    final mode = data['mode'], target = data['target'];
    if (!(mode == 'enroll'
        ? target == null
        : (mode == 'rotate' || mode == 'bind-legacy') &&
              _matches(_actor, target))) {
      _invalid();
    }
    _bytes(data['code'], 32);
    return RemoteInvitationV2._(
      _scope(data),
      mode as String,
      target as String?,
      data['code'] as String,
      data['expiresAt'] as int,
    );
  }
  const RemoteInvitationV2._(
    this.scope,
    this.mode,
    this.target,
    this.code,
    this.expiresAt,
  );
  final RemoteScope scope;
  final String mode, code;
  final String? target;
  final int expiresAt;
  bool isLiveAt(int now) =>
      _time(now) && expiresAt > now && expiresAt - now <= 300000;
  Map<String, dynamic> toJson() => {
    'v': 2,
    ...scope.toJson(),
    'mode': mode,
    'target': target,
    'code': code,
    'expiresAt': expiresAt,
  };
  List<int> transcript(String publicKey, String name) {
    _fingerprint(publicKey);
    if (!_name(name)) _invalid();
    return utf8.encode(
      [
        'axis/remote-enrollment-proof/v2',
        mode,
        target ?? '-',
        scope.endpoint,
        scope.tlsFingerprint,
        scope.runtimeId,
        scope.journalId,
        sha256.convert(utf8.encode(code)).toString(),
        expiresAt.toString(),
        publicKey,
        name,
      ].join('\n'),
    );
  }
}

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
    final h = _decode(health), i = _decode(identity);
    if (!_keys(h, {'ok', 'transport', 'capabilities'}) ||
        h['ok'] != true ||
        h['transport'] != 'synthetic-remote-tls-v2' ||
        h['capabilities'] is! List ||
        h['capabilities'].length != 2 ||
        h['capabilities'][0] != 'history-v1' ||
        h['capabilities'][1] != 'enrollment-v2' ||
        !_keys(i, {'runtimeId', 'journalId', 'tlsFingerprint'}) ||
        i['runtimeId'] != nativeVerifiedScope.runtimeId ||
        i['journalId'] != nativeVerifiedScope.journalId ||
        i['tlsFingerprint'] != nativeVerifiedScope.tlsFingerprint) {
      _invalid();
    }
    return RemoteVerifiedV2._(nativeVerifiedScope);
  }
  const RemoteVerifiedV2._(this.scope);
  final RemoteScope scope;
}

final class RemoteCredentialV2 {
  factory RemoteCredentialV2.parse(
    String raw, {
    required RemoteVerifiedV2 verified,
    required String nativePublicKey,
    required int now,
  }) {
    final d = _decode(raw);
    if (!_keys(d, {
          'version',
          ..._scopeKeys,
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
        !_matches(_actor, d['actorId']) ||
        !_matches(_hex, d['installationFingerprint']) ||
        d['installationFingerprint'] != _fingerprint(nativePublicKey) ||
        _scope(d) != verified.scope ||
        !_time(d['deviceCreatedAt']) ||
        !_time(d['credentialIssuedAt']) ||
        d['expiresAt'] is! int) {
      _invalid();
    }
    _bytes(d['token'], 32);
    final r = RemoteCredentialV2._(
      verified.scope,
      d['actorId'] as String,
      d['installationFingerprint'] as String,
      d['deviceCreatedAt'] as int,
      d['credentialIssuedAt'] as int,
      d['expiresAt'] as int,
      d['token'] as String,
    );
    if (!r.isLiveAt(now)) _invalid();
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
      _time(now) &&
      _time(deviceCreatedAt) &&
      _time(credentialIssuedAt) &&
      deviceCreatedAt <= credentialIssuedAt &&
      credentialIssuedAt <= now &&
      expiresAt > now &&
      expiresAt - credentialIssuedAt == _ttl;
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
    if (!confirmed || invitation.scope != verified.scope || !_name(name)) {
      _invalid();
    }
    _fingerprint(publicKey);
    _bytes(signature, 64);
    if (invitation.mode == 'bind-legacy') {
      if (legacy == null ||
          prior != null ||
          legacy.scope != verified.scope ||
          legacy.actorId != invitation.target) {
        _invalid();
      }
    } else if (legacy != null ||
        (invitation.mode == 'enroll' && prior != null)) {
      _invalid();
    }
    if (prior != null &&
        (prior.actorId != invitation.target ||
            prior.scope.runtimeId != verified.scope.runtimeId ||
            prior.scope.journalId != verified.scope.journalId ||
            prior.installationFingerprint != _fingerprint(publicKey))) {
      _invalid();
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
      _invalid();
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
    if (_sentAt == null || _resolved) _invalid();
    _resolved = true;
    if (!identical(current, verified) ||
        status != 201 ||
        !_time(now) ||
        now < _sentAt!) {
      _invalid();
    }
    final d = _decode(raw);
    if (!_keys(d, {'device', 'token', 'credentialIssuedAt'}) ||
        !_time(d['credentialIssuedAt'])) {
      _invalid();
    }
    final device = d['device'];
    if (!_keys(device, {
          'id',
          'name',
          'role',
          'createdAt',
          'expiresAt',
          'revokedAt',
        }) ||
        !_matches(_actor, device['id']) ||
        device['name'] != name ||
        device['role'] != 'approver' ||
        device['revokedAt'] != null ||
        !_time(device['createdAt']) ||
        device['expiresAt'] is! int) {
      _invalid();
    }
    _bytes(d['token'], 32);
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
      _invalid();
    }
    final r = RemoteCredentialV2._(
      verified.scope,
      device['id'] as String,
      _fingerprint(publicKey),
      created,
      issued,
      device['expiresAt'] as int,
      d['token'] as String,
    );
    if (!r.isLiveAt(now)) _invalid();
    return r;
  }
}
