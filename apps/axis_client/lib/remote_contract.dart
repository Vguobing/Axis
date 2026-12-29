// Pure remote JSON contracts. No socket, Flutter channel, or platform dependency.
import 'dart:convert';

const _scopeKeys = {'endpoint', 'tlsFingerprint', 'runtimeId', 'journalId'};
const _invitationKeys = {'v', ..._scopeKeys, 'code', 'expiresAt'};
const _maxSafeInteger = 9007199254740991;
final _hex = RegExp(r'[0-9a-f]{64}');
final _secretPattern = RegExp(r'[A-Za-z0-9_-]{43}');
final _actorPattern = RegExp(
  r'remote-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
);
final _endpointPattern = RegExp(
  r'https://((?:0|[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]{0,2})){3}):([1-9][0-9]{3,4})',
);

bool _exact(RegExp pattern, Object? value) =>
    value is String && pattern.matchAsPrefix(value)?.end == value.length;

bool _keys(Map<String, dynamic> data, Set<String> keys) =>
    data.length == keys.length && data.keys.every(keys.contains);

bool isRemoteActorId(Object? value) => _exact(_actorPattern, value);

bool _secret(Object? value) {
  if (!_exact(_secretPattern, value)) return false;
  try {
    final s = value as String;
    return base64Url.encode(base64Url.decode('$s=')).replaceAll('=', '') == s;
  } on FormatException {
    return false;
  }
}

bool _positiveTime(Object? value) =>
    value is int && value > 0 && value <= _maxSafeInteger;

Never _invalid() =>
    throw const FormatException('Invalid remote scope or input');

// Fixed, deliberately generic error: never include URL, token, data, or
// platform exception text that could expose a sensitive request.
final class RemoteTransportException implements Exception {
  const RemoteTransportException(this.code);
  final String code;
  @override
  String toString() => 'Remote transport: $code';
}

final class RemoteScope {
  factory RemoteScope.fromJson(
    Map<String, dynamic> value, {
    bool allowTestLoopback = false,
  }) {
    if (!_keys(value, _scopeKeys) ||
        !_exact(_hex, value['tlsFingerprint']) ||
        !_exact(_hex, value['runtimeId']) ||
        !_exact(_hex, value['journalId'])) {
      _invalid();
    }
    final endpoint = value['endpoint'];
    if (endpoint is! String || endpoint.length > 128) _invalid();
    final match = _endpointPattern.matchAsPrefix(endpoint);
    if (match == null || match.end != endpoint.length) _invalid();
    final octets = match.group(1)!.split('.').map(int.parse).toList();
    final port = int.parse(match.group(2)!);
    if (octets.any((n) => n > 255) || port < 1024 || port > 65535) _invalid();
    final a = octets[0], b = octets[1];
    if (!(a == 10 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (allowTestLoopback && match.group(1) == '127.0.0.1'))) {
      _invalid();
    }
    return RemoteScope._(
      endpoint,
      match.group(1)!,
      port,
      value['tlsFingerprint'] as String,
      value['runtimeId'] as String,
      value['journalId'] as String,
    );
  }
  const RemoteScope._(
    this.endpoint,
    this.host,
    this.port,
    this.tlsFingerprint,
    this.runtimeId,
    this.journalId,
  );
  final String endpoint, host, tlsFingerprint, runtimeId, journalId;
  final int port;
  Map<String, dynamic> toJson() => {
    'endpoint': endpoint,
    'tlsFingerprint': tlsFingerprint,
    'runtimeId': runtimeId,
    'journalId': journalId,
  };
  @override
  bool operator ==(Object other) =>
      other is RemoteScope &&
      other.endpoint == endpoint &&
      other.tlsFingerprint == tlsFingerprint &&
      other.runtimeId == runtimeId &&
      other.journalId == journalId;
  @override
  int get hashCode =>
      Object.hash(endpoint, tlsFingerprint, runtimeId, journalId);
}

final class RemoteInvitation {
  factory RemoteInvitation.fromJson(
    Map<String, dynamic> value, {
    bool allowTestLoopback = false,
  }) {
    if (!_keys(value, _invitationKeys) ||
        value['v'] is! int ||
        value['v'] != 1 ||
        !_secret(value['code']) ||
        !_positiveTime(value['expiresAt'])) {
      _invalid();
    }
    final scope = RemoteScope.fromJson({
      for (final key in _scopeKeys) key: value[key],
    }, allowTestLoopback: allowTestLoopback);
    return RemoteInvitation._(
      scope,
      value['code'] as String,
      value['expiresAt'] as int,
    );
  }
  const RemoteInvitation._(this.scope, this.code, this.expiresAt);
  final RemoteScope scope;
  final String code;
  final int expiresAt;
  bool isLiveAt(int now) =>
      now >= 0 && expiresAt > now && expiresAt - now <= 5 * 60 * 1000;
  Map<String, dynamic> toJson() => {
    'v': 1,
    ...scope.toJson(),
    'code': code,
    'expiresAt': expiresAt,
  };
}

final class RemoteResponse {
  const RemoteResponse(this.status, this.body);
  final int status;
  final Map<String, dynamic> body;
}
