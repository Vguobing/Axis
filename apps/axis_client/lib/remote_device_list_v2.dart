// Distinct V2 desktop device authorization read model. No network, mutation,
// key material, or V1 parser changes. "active" is lifecycle status at the
// host's observedAt, NOT an online or reachable device.
import 'remote_contract.dart';

const _maxTime = 9007199254740991;
const _ttl = 86400000;
const _maxDevices = 1000;
final _hex = RegExp(r'[0-9a-f]{64}');
final _actor = RegExp(
  r'remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}',
);
bool _match(RegExp regex, Object? value) =>
    value is String && regex.matchAsPrefix(value)?.end == value.length;
bool _keys(Object? value, Set<String> keys) =>
    value is Map<String, dynamic> &&
    value.length == keys.length &&
    value.keys.every(keys.contains);
bool _time(Object? value) => value is int && value >= 0 && value <= _maxTime;
bool _label(Object? value) {
  if (value is! String ||
      value.isEmpty ||
      value.length > 64 ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
    return false;
  }
  final units = value.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final unit = units[i];
    if (unit >= 0xd800 && unit <= 0xdbff) {
      if (++i >= units.length || units[i] < 0xdc00 || units[i] > 0xdfff) {
        return false;
      }
    } else if (unit >= 0xdc00 && unit <= 0xdfff) {
      return false;
    }
  }
  return true;
}

Never _invalid() =>
    throw const RemoteTransportException('remote_v2_device_list_unverified');

enum RemoteAuthorizationLifecycle { active, expired, revoked }

final class RemoteDeviceAuthorizationV2 {
  factory RemoteDeviceAuthorizationV2._parse(Object? raw, int observedAt) {
    if (raw is! Map<String, dynamic> ||
        !_keys(raw, {
          'id',
          'name',
          'role',
          'enrollmentVersion',
          'createdAt',
          'credentialIssuedAt',
          'expiresAt',
          'revokedAt',
          'authorizationState',
        }) ||
        !_match(_actor, raw['id']) ||
        !_label(raw['name']) ||
        raw['role'] != 'approver' ||
        raw['enrollmentVersion'] is! int ||
        ![1, 2].contains(raw['enrollmentVersion']) ||
        !_time(raw['createdAt']) ||
        !_time(raw['credentialIssuedAt']) ||
        !_time(raw['expiresAt']) ||
        (raw['revokedAt'] != null && !_time(raw['revokedAt']))) {
      _invalid();
    }
    final created = raw['createdAt'] as int,
        issued = raw['credentialIssuedAt'] as int,
        expires = raw['expiresAt'] as int,
        revoked = raw['revokedAt'] as int?,
        version = raw['enrollmentVersion'] as int;
    if (issued < created ||
        issued > observedAt ||
        expires - issued != _ttl ||
        (version == 1 && issued != created) ||
        (revoked != null && (revoked < issued || revoked > observedAt))) {
      _invalid();
    }
    final lifecycle = revoked != null
        ? RemoteAuthorizationLifecycle.revoked
        : expires <= observedAt
        ? RemoteAuthorizationLifecycle.expired
        : RemoteAuthorizationLifecycle.active;
    if (raw['authorizationState'] != lifecycle.name) {
      _invalid();
    }
    return RemoteDeviceAuthorizationV2._(
      raw['id'] as String,
      raw['name'] as String,
      version,
      created,
      issued,
      expires,
      revoked,
      lifecycle,
    );
  }
  const RemoteDeviceAuthorizationV2._(
    this.id,
    this.name,
    this.enrollmentVersion,
    this.createdAt,
    this.credentialIssuedAt,
    this.expiresAt,
    this.revokedAt,
    this.lifecycle,
  );
  final String id, name;
  final int enrollmentVersion, createdAt, credentialIssuedAt, expiresAt;
  final int? revokedAt;
  final RemoteAuthorizationLifecycle lifecycle;
}

final class RemoteDeviceAuthorizationListV2 {
  /// Input must have been fetched over the exact current verified local
  /// admin connection. Validate host scope; never use V1 fallback to infer
  /// V2 data; no state based on local client clock.
  factory RemoteDeviceAuthorizationListV2.parse(
    Map<String, dynamic> raw, {
    required String runtimeId,
    required String journalId,
  }) {
    if (!_match(_hex, runtimeId) ||
        !_match(_hex, journalId) ||
        !_keys(raw, {
          'pairingVersion',
          'runtimeId',
          'journalId',
          'observedAt',
          'devices',
        }) ||
        raw['pairingVersion'] is! int ||
        raw['pairingVersion'] != 2 ||
        raw['runtimeId'] != runtimeId ||
        raw['journalId'] != journalId ||
        !_time(raw['observedAt']) ||
        raw['devices'] is! List) {
      _invalid();
    }
    final rows = raw['devices'] as List, observedAt = raw['observedAt'] as int;
    if (rows.length > _maxDevices) {
      _invalid();
    }
    final ids = <String>{};
    final result = <RemoteDeviceAuthorizationV2>[];
    for (final row in rows) {
      final item = RemoteDeviceAuthorizationV2._parse(row, observedAt);
      if (!ids.add(item.id)) {
        _invalid();
      }
      if (result.isNotEmpty) {
        final previous = result.last;
        if (item.createdAt < previous.createdAt ||
            (item.createdAt == previous.createdAt &&
                item.id.compareTo(previous.id) <= 0)) {
          _invalid();
        }
      }
      result.add(item);
    }
    return RemoteDeviceAuthorizationListV2._(
      runtimeId,
      journalId,
      observedAt,
      List.unmodifiable(result),
    );
  }
  const RemoteDeviceAuthorizationListV2._(
    this.runtimeId,
    this.journalId,
    this.observedAt,
    this.devices,
  );
  final String runtimeId, journalId;
  final int observedAt;
  final List<RemoteDeviceAuthorizationV2> devices;
}
