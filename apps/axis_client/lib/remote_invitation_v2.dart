// Pure V2 invitation / wire validation, shared by desktop administration
// and mobile enrollment. No Flutter dependency (AxisApi also runs in the
// standalone Dart VM for host protocol smoke tests).
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'remote_contract.dart';

/// Internal shared wire value validation; no network, storage or authority.
abstract final class RemoteV2WireValues {
  static const ttl = 86400000;
  static const maxTime = 9007199254740991 - ttl;
  static const scopeKeys = {
    'endpoint',
    'tlsFingerprint',
    'runtimeId',
    'journalId',
  };
  static final actor = RegExp(
    r'remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}',
  );
  static final hex = RegExp(r'[0-9a-f]{64}');
  static final b64 = RegExp(r'[A-Za-z0-9_-]+');
  static Never invalid() =>
      throw const FormatException('Invalid v2 enrollment');
  static bool matches(RegExp p, Object? s) =>
      s is String && p.matchAsPrefix(s)?.end == s.length;
  static bool time(Object? s) => s is int && s >= 0 && s <= maxTime;
  static bool keys(Object? s, Set<String> keys) =>
      s is Map && s.length == keys.length && s.keys.every(keys.contains);
  static List<int> bytes(Object? s, int n) {
    if (!matches(b64, s) || (s as String).length != (n * 8 + 5) ~/ 6) {
      invalid();
    }
    try {
      final bytes = base64Url.decode(base64Url.normalize(s));
      if (bytes.length == n &&
          base64Url.encode(bytes).replaceAll('=', '') == s) {
        return bytes;
      }
    } catch (_) {}
    invalid();
  }

  static bool wellFormed(String s) {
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

  static bool name(Object? s) =>
      s is String &&
      s.length <= 64 &&
      s.trim().isNotEmpty &&
      wellFormed(s) &&
      !RegExp(r'[\x00-\x1f\x7f]').hasMatch(s);
  static Map<String, dynamic> decode(String raw) {
    // Server uses compact JSON.stringify. Roundtrip rejects duplicate decoded
    // keys, ambiguous number/string representations and trailing whitespace.
    if (raw.length > 16384 || !wellFormed(raw)) invalid();
    try {
      final data = jsonDecode(raw);
      if (data is Map<String, dynamic> && jsonEncode(data) == raw) return data;
    } catch (_) {}
    invalid();
  }

  static RemoteScope scope(
    Map<String, dynamic> data, {
    bool allowTestLoopback = false,
  }) => RemoteScope.fromJson({
    for (final k in scopeKeys) k: data[k],
  }, allowTestLoopback: allowTestLoopback);
  static String fingerprint(String publicKey) {
    final raw = bytes(publicKey, 65);
    if (raw.first != 4) invalid();
    // Native proof adapter must validate the actual curve point.
    return sha256.convert(raw).toString();
  }
}

final class RemoteInvitationV2 {
  factory RemoteInvitationV2.parse(
    String raw, {
    bool allowTestLoopback = false,
  }) {
    final data = RemoteV2WireValues.decode(raw);
    if (!RemoteV2WireValues.keys(data, {
          'v',
          ...RemoteV2WireValues.scopeKeys,
          'mode',
          'target',
          'code',
          'expiresAt',
        }) ||
        data['v'] is! int ||
        data['v'] != 2 ||
        !RemoteV2WireValues.time(data['expiresAt'])) {
      RemoteV2WireValues.invalid();
    }
    final mode = data['mode'], target = data['target'];
    if (!(mode == 'enroll'
        ? target == null
        : (mode == 'rotate' || mode == 'bind-legacy') &&
              RemoteV2WireValues.matches(RemoteV2WireValues.actor, target))) {
      RemoteV2WireValues.invalid();
    }
    RemoteV2WireValues.bytes(data['code'], 32);
    return RemoteInvitationV2._(
      RemoteV2WireValues.scope(data, allowTestLoopback: allowTestLoopback),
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
      RemoteV2WireValues.time(now) &&
      expiresAt > now &&
      expiresAt - now <= 300000;
  Map<String, dynamic> toJson() => {
    'v': 2,
    ...scope.toJson(),
    'mode': mode,
    'target': target,
    'code': code,
    'expiresAt': expiresAt,
  };
  List<int> transcript(String publicKey, String name) {
    RemoteV2WireValues.fingerprint(publicKey);
    if (!RemoteV2WireValues.name(name)) RemoteV2WireValues.invalid();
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
