// Pure WAN v1 protocol candidate. Not imported into actual iOS transport or
// pairing. Trusted provisioning policy is separate from untrusted invitation.
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const _v = 1;
final _hex32 = RegExp(r'^[0-9a-f]{32}$');
final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _actor = RegExp(
  r'^remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);
final _dnsLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]*[a-z0-9])?$');
final _dnsTld = RegExp(r'^[a-z]{2,63}$');
Never _deny() => throw const FormatException('wan_scope_denied');
bool _match(Object? x, RegExp re) =>
    x is String && re.matchAsPrefix(x)?.end == x.length;
bool _hex(Object? x) => _match(x, _hex64);
bool _route(Object? x) =>
    _match(x, _hex32) && x != '00000000000000000000000000000000';
bool _dns(Object? x) {
  if (x is! String || x.length > 253 || !x.contains('.')) return false;
  final parts = x.split('.');
  return parts.every(
        (p) =>
            p.isNotEmpty &&
            p.length <= 63 &&
            !p.startsWith('xn--') &&
            _match(p, _dnsLabel),
      ) &&
      _match(parts.last, _dnsTld) &&
      !['local', 'localhost', 'onion'].contains(parts.last);
}

Map<String, Object?> _fields(Object? x, Set<String> keys) {
  if (x is! Map || x.length != keys.length || !keys.every(x.containsKey)) {
    _deny();
  }
  return {for (final k in keys) k: x[k]};
}

String _ep(Object? host) => 'https://$host:443';
Map<String, Object?> canonicalWANPolicy(Object? x) {
  final p = _fields(x, {'routeDomain', 'controlHost', 'outerTlsFingerprint'});
  final domain = p['routeDomain'], control = p['controlHost'];
  if (!_dns(domain) ||
      !_dns(control) ||
      domain == control ||
      (control as String).endsWith('.$domain') ||
      !_hex(p['outerTlsFingerprint']) ||
      (domain as String).length + 33 > 253) {
    _deny();
  }
  return Map.unmodifiable(p);
}

Map<String, Object?> canonicalWANScope(Object? x, Object? policy) {
  final p = canonicalWANPolicy(policy),
      s = _fields(x, {
        'v',
        'routeId',
        'endpoint',
        'innerTlsFingerprint',
        'runtimeId',
        'journalId',
      });
  final host = '${s['routeId']}.${p['routeDomain']}';
  if (s['v'] is! int ||
      s['v'] != _v ||
      !_route(s['routeId']) ||
      !_dns(host) ||
      s['endpoint'] != _ep(host) ||
      ![
        'innerTlsFingerprint',
        'runtimeId',
        'journalId',
      ].every((k) => _hex(s[k])) ||
      s['innerTlsFingerprint'] == p['outerTlsFingerprint']) {
    _deny();
  }
  return Map.unmodifiable(s);
}

String expectedWANInnerDNS(Object? scope, Object? policy) {
  final p = canonicalWANPolicy(policy), s = canonicalWANScope(scope, p);
  return '${s['routeId']}.${p['routeDomain']}';
}

bool _safeTime(Object? x) => x is int && x > 0 && x <= 9007199254740991;
void _time(int now, Object? issued, Object? expires, int max) {
  if (!_safeTime(now) || !_safeTime(issued) || !_safeTime(expires)) _deny();
  final i = issued as int, e = expires as int;
  if (i > now || now >= e || e <= i || e - i > max) _deny();
}

Uint8List _encode(List<Object?> items) =>
    Uint8List.fromList(utf8.encode(jsonEncode(items)));
Uint8List wanDeviceTranscript(
  Object? scope,
  Object? policy,
  Object? raw, {
  required int now,
}) {
  final s = canonicalWANScope(scope, policy),
      d = _fields(raw, {
        'actorId',
        'installationFingerprint',
        'intent',
        'nonce',
        'issuedAt',
        'expiresAt',
      });
  if (!_match(d['actorId'], _actor) ||
      !_hex(d['installationFingerprint']) ||
      !['authenticate', 'renew'].contains(d['intent']) ||
      !_hex(d['nonce'])) {
    _deny();
  }
  _time(now, d['issuedAt'], d['expiresAt'], 60000);
  return _encode([
    'axis/wan-device-proof/v1',
    s['v'],
    s['routeId'],
    s['endpoint'],
    s['innerTlsFingerprint'],
    s['runtimeId'],
    s['journalId'],
    d['actorId'],
    d['installationFingerprint'],
    d['intent'],
    d['nonce'],
    d['issuedAt'],
    d['expiresAt'],
  ]);
}

Uint8List wanRelayRegistrationTranscript(
  Object? policy,
  Object? raw, {
  required int now,
}) {
  final p = canonicalWANPolicy(policy),
      d = _fields(raw, {
        'routeId',
        'controlEndpoint',
        'registrationId',
        'nonce',
        'issuedAt',
        'expiresAt',
      });
  if (!_route(d['routeId']) ||
      d['controlEndpoint'] != _ep(p['controlHost']) ||
      !_hex(d['registrationId']) ||
      !_hex(d['nonce'])) {
    _deny();
  }
  _time(now, d['issuedAt'], d['expiresAt'], 30000);
  return _encode([
    'axis/wan-relay-registration/v1',
    _v,
    d['routeId'],
    d['controlEndpoint'],
    p['outerTlsFingerprint'],
    d['registrationId'],
    d['nonce'],
    d['issuedAt'],
    d['expiresAt'],
  ]);
}

String wanRelayRegistrationMAC(
  Object? policy,
  Object? raw,
  Object? key, {
  required int now,
}) {
  if (!_hex(key)) _deny();
  final text = key as String;
  final bytes = List<int>.generate(
    32,
    (i) => int.parse(text.substring(i * 2, i * 2 + 2), radix: 16),
  );
  return Hmac(
    sha256,
    bytes,
  ).convert(wanRelayRegistrationTranscript(policy, raw, now: now)).toString();
}

String wanTranscriptDigest(List<int> bytes) => sha256.convert(bytes).toString();
