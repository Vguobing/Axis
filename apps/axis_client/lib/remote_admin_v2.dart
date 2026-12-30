// Opt-in V2 local admin contract. Pure data/crypto: no socket, migration,
// platform channel, token storage, retry, or change to the existing V1 API.
// Future AxisApi integration must call this inside its existing single-flight,
// direct loopback, no-redirect, bounded-response, fresh-proof boundary.
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'remote_contract.dart';
import 'remote_invitation_v2.dart';
import 'remote_device_list_v2.dart';

typedef RemoteAdminJson = Map<String, dynamic>;
const _proofAge = 30000;
const _maxTime = 9007199254740991 - 35000;
final _hex = RegExp(r'[0-9a-f]{64}');
final _actor = RegExp(
  r'remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}',
);
final _interface = RegExp(r'[A-Za-z0-9_.:-]{1,32}');
final _reason = RegExp(r'[a-z_]{1,64}');
final _secret = RegExp(r'[A-Za-z0-9_-]{43}');
bool _match(RegExp pattern, Object? value) =>
    value is String && pattern.matchAsPrefix(value)?.end == value.length;
bool _keys(Object? value, Set<String> keys) =>
    value is Map<String, dynamic> &&
    value.length == keys.length &&
    value.keys.every(keys.contains);
bool _time(int time) => time > 0 && time <= _maxTime;
bool _port(int port) => port >= 1024 && port <= 65535;
String _sign(String token, String text) =>
    Hmac(sha256, utf8.encode(token)).convert(utf8.encode(text)).toString();
bool _constantEqual(String expected, Object? proof) {
  if (!_match(_hex, proof)) return false;
  final candidate = proof as String;
  var difference = 0;
  for (var i = 0; i < expected.length; i++) {
    difference |= expected.codeUnitAt(i) ^ candidate.codeUnitAt(i);
  }
  return difference == 0;
}

String _nonce() {
  final random = Random.secure();
  return List.generate(
    32,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

bool _canonicalToken(String token) {
  if (!_match(_secret, token)) return false;
  try {
    return base64Url.encode(base64Url.decode('$token=')).replaceAll('=', '') ==
        token;
  } on FormatException {
    return false;
  }
}

Never _invalid() =>
    throw const RemoteTransportException('remote_v2_invalid_input');
Never _unverified() =>
    throw const RemoteTransportException('remote_v2_unverified');
Never _unknown() =>
    throw const RemoteTransportException('remote_v2_outcome_unknown');

/// Previously authenticated local host identity, not a discovered QR address.
/// Caller must create from the already-verified AxisApi connection; fresh
/// independent proof below verifies it again before any action is constructed.
final class RemoteAdminV2Identity {
  RemoteAdminV2Identity({
    required this.runtimeId,
    required this.instanceId,
    required this.journalId,
    required this.port,
  }) {
    if (!_match(_hex, runtimeId) ||
        !_match(_hex, instanceId) ||
        !_match(_hex, journalId) ||
        !_port(port)) {
      _invalid();
    }
  }
  final String runtimeId, instanceId, journalId;
  final int port;
  Uri get base => Uri.parse('http://127.0.0.1:$port');
  bool matchesScope(RemoteScope scope) =>
      scope.runtimeId == runtimeId && scope.journalId == journalId;
}

enum RemoteAdminV2Mode {
  enroll('enroll'),
  rotate('rotate'),
  bindLegacy('bind-legacy');

  const RemoteAdminV2Mode(this.wire);
  final String wire;
}

/// Exact user-approved action, immutable. Requiring [confirmed] is not UI
/// evidence by itself: UI must display actual mode/target/scope before calling.
final class RemoteAdminV2Consent {
  /// Explicit read-only action. No migration or listener activation.
  factory RemoteAdminV2Consent.readDevices() =>
      RemoteAdminV2Consent._('devices-v2', {'pairingVersion': 2}, [2]);

  factory RemoteAdminV2Consent.prepare({required bool confirmed}) {
    if (!confirmed) _invalid();
    return RemoteAdminV2Consent._(
      'prepare-v2',
      {'confirm': true, 'pairingVersion': 2},
      [true, 2],
    );
  }

  factory RemoteAdminV2Consent.start({
    required bool confirmed,
    required String interfaceName,
    required String address,
    required int port,
  }) {
    if (!confirmed || !_match(_interface, interfaceName) || !_port(port)) {
      _invalid();
    }
    try {
      RemoteScope.fromJson({
        'endpoint': 'https://$address:$port',
        'tlsFingerprint': '0' * 64,
        'runtimeId': '0' * 64,
        'journalId': '0' * 64,
      });
    } catch (_) {
      _invalid();
    }
    return RemoteAdminV2Consent._(
      'start',
      {
        'interfaceName': interfaceName,
        'address': address,
        'port': port,
        'confirm': true,
        'pairingVersion': 2,
      },
      [interfaceName, address, port, true, 2],
    );
  }

  factory RemoteAdminV2Consent.invite({
    required bool confirmed,
    required RemoteAdminV2Mode mode,
    required String? target,
    required RemoteScope activeScope,
  }) {
    if (!confirmed ||
        !(mode == RemoteAdminV2Mode.enroll
            ? target == null
            : _match(_actor, target))) {
      _invalid();
    }
    // Scope is also bound into our reply check, though not a field of the
    // exact V2 invite HMAC grammar. Transport/UI must refresh active status.
    return RemoteAdminV2Consent._(
      'invite',
      {
        'confirm': true,
        'pairingVersion': 2,
        'mode': mode.wire,
        'target': target,
      },
      [true, 2, mode.wire, target],
      activeScope,
    );
  }
  RemoteAdminV2Consent._(
    this.action,
    RemoteAdminJson params,
    List<Object?> binding, [
    this.activeScope,
  ]) : params = Map.unmodifiable(params),
       _binding = List.unmodifiable(binding);
  final String action;
  final RemoteAdminJson params;
  final List<Object?> _binding;
  final RemoteScope? activeScope;
  bool _consumed = false;
}

/// One-shot authorization. Health is a capability hint, not authentication;
/// both V1 proof domains must verify the *same* previously authorized identity.
/// Adapter obtains health and challenge anonymously, over direct local HTTP,
/// and must NOT follow redirects or dispatch on error. The actual server also
/// independently denies V2 actions unless its explicit opt-in is enabled.
final class RemoteAdminV2Attempt {
  RemoteAdminV2Attempt({
    required this.identity,
    required this.consent,
    required this.confirmedAt,
  }) : challenge = _nonce() {
    if (consent._consumed ||
        !_time(confirmedAt) ||
        (consent.activeScope != null &&
            !identity.matchesScope(consent.activeScope!))) {
      _invalid();
    }
    consent._consumed = true;
  }
  final RemoteAdminV2Identity identity;
  final RemoteAdminV2Consent consent;
  final int confirmedAt;
  final String challenge;
  bool _finished = false;

  Uri get healthUri => identity.base.resolve('/api/health');
  Uri get proofUri =>
      identity.base.resolve('/api/host/identity?challenge=$challenge');

  RemoteAdminV2Request authorize({
    required String credential,
    required Uri healthSource,
    required RemoteAdminJson health,
    required Uri proofSource,
    required RemoteAdminJson proof,
    required int now,
  }) {
    if (_finished) _unverified();
    _finished = true;
    final capabilities = health['capabilities'];
    if (healthSource != healthUri ||
        proofSource != proofUri ||
        !_time(now) ||
        now < confirmedAt ||
        now - confirmedAt >= _proofAge ||
        !_canonicalToken(credential) ||
        health['ok'] != true ||
        health['protocol'] is! int ||
        health['protocol'] != 1 ||
        health['host'] != '127.0.0.1' ||
        capabilities is! List ||
        capabilities.length > 64 ||
        capabilities.any((cap) => cap is! String) ||
        capabilities.toSet().length != capabilities.length ||
        !capabilities.toSet().containsAll({
          'host-proof-v1',
          'journal-proof-v1',
          'remote-control-v1',
          'remote-control-v2',
          if (consent.action == 'devices-v2') 'remote-device-list-v2',
        })) {
      _unverified();
    }
    final runtime = _sign(credential, 'axis/runtime-identity/v1');
    final port = identity.port,
        instance = identity.instanceId,
        journal = identity.journalId;
    if (!_constantEqual(runtime, identity.runtimeId) ||
        !_keys(proof, {
          'runtimeId',
          'instanceId',
          'port',
          'nonce',
          'proof',
          'journalId',
          'journalProof',
        }) ||
        proof['runtimeId'] != runtime ||
        proof['instanceId'] != instance ||
        proof['port'] is! int ||
        proof['port'] != port ||
        proof['nonce'] != challenge ||
        proof['journalId'] != journal ||
        !_constantEqual(
          _sign(
            credential,
            [
              'axis/host-proof/v1',
              runtime,
              instance,
              '$port',
              challenge,
            ].join('\n'),
          ),
          proof['proof'],
        ) ||
        !_constantEqual(
          _sign(
            credential,
            [
              'axis/journal-proof/v1',
              runtime,
              instance,
              '$port',
              challenge,
              journal,
            ].join('\n'),
          ),
          proof['journalProof'],
        )) {
      _unverified();
    }

    final nonce = _nonce();
    final signed = _sign(
      credential,
      jsonEncode([
        'axis/host-remote-control/v1',
        runtime,
        instance,
        port,
        journal,
        nonce,
        now,
        consent.action,
        consent._binding,
      ]),
    );
    return RemoteAdminV2Request._(
      identity,
      consent,
      Map.unmodifiable({
        'runtimeId': runtime,
        'instanceId': instance,
        'port': port,
        'journalId': journal,
        'nonce': nonce,
        'issuedAt': now,
        'action': consent.action,
        'params': consent.params,
        'proof': signed,
      }),
    );
  }
}

/// Does not contain the bearer credential. Transport must consume once, use
/// exact endpoint and journal header, and not log the body or invitation code.
/// After any uncertain response, query status instead of replaying.
final class RemoteAdminV2Request {
  RemoteAdminV2Request._(this.identity, this._consent, this._body);
  final RemoteAdminV2Identity identity;
  final RemoteAdminV2Consent _consent;
  final RemoteAdminJson _body;
  bool _dispatched = false, _replied = false;
  Uri get uri => identity.base.resolve('/api/host/remote/${_consent.action}');
  String get journalHeader => identity.journalId;

  RemoteAdminJson takeBody({required Uri destination, required int now}) {
    if (_dispatched ||
        destination != uri ||
        !_time(now) ||
        now < _body['issuedAt'] ||
        now - (_body['issuedAt'] as int) >= _proofAge) {
      _unverified();
    }
    _dispatched = true;
    return _body;
  }

  /// Only call after transport confirms exact current authenticated host,
  /// no redirects, HTTP 200, size bounds and canonical JSON.
  Object acceptReply({
    required Uri source,
    required RemoteAdminJson response,
    required int now,
  }) {
    if (!_dispatched || _replied) _unknown();
    _replied = true;
    if (source != uri || !_time(now)) _unknown();
    switch (_consent.action) {
      case 'devices-v2':
        return RemoteDeviceAuthorizationListV2.parse(
          response,
          runtimeId: identity.runtimeId,
          journalId: identity.journalId,
        );
      case 'prepare-v2':
        if (!_keys(response, {'preparation'}) ||
            !_keys(response['preparation'], {'prepared', 'pairingVersion'})) {
          _unknown();
        }
        final value = response['preparation'] as RemoteAdminJson;
        if (value['prepared'] != true ||
            value['pairingVersion'] is! int ||
            value['pairingVersion'] != 2) {
          _unknown();
        }
        return const RemoteAdminV2Prepared();
      case 'start':
        final active = RemoteAdminV2Active.parse(response, identity);
        if (active.interfaceName != _consent.params['interfaceName'] ||
            active.scope.host != _consent.params['address'] ||
            active.scope.port != _consent.params['port']) {
          _unknown();
        }
        return active;
      case 'invite':
        if (!_keys(response, {'invitation'})) _unknown();
        try {
          final invite = RemoteInvitationV2.parse(
            jsonEncode(response['invitation']),
          );
          if (invite.scope != _consent.activeScope ||
              invite.mode != _consent.params['mode'] ||
              invite.target != _consent.params['target'] ||
              !invite.isLiveAt(now)) {
            _unknown();
          }
          return invite;
        } catch (_) {
          _unknown();
        }
      default:
        _unknown();
    }
  }
}

final class RemoteAdminV2Prepared {
  const RemoteAdminV2Prepared();
}

/// V2 active status only; an old V1 active status must never authorize V2
/// invitation display. Ordinary closed/start/stop status remains V1 contract.
final class RemoteAdminV2Active {
  factory RemoteAdminV2Active.parse(
    RemoteAdminJson response,
    RemoteAdminV2Identity identity,
  ) {
    if (!_keys(response, {'status'}) ||
        response['status'] is! RemoteAdminJson) {
      _unknown();
    }
    final status = response['status'] as RemoteAdminJson;
    if (!_keys(status, {
          'state',
          'interfaceName',
          'address',
          'port',
          'scope',
          'pairingVersion',
          if (status.containsKey('reason')) 'reason',
        }) ||
        status['state'] != 'active' ||
        status['pairingVersion'] is! int ||
        status['pairingVersion'] != 2 ||
        !_match(_interface, status['interfaceName']) ||
        status['port'] is! int ||
        (status.containsKey('reason') && !_match(_reason, status['reason']))) {
      _unknown();
    }
    try {
      final scope = RemoteScope.fromJson(status['scope'] as RemoteAdminJson);
      if (!identity.matchesScope(scope) ||
          scope.host != status['address'] ||
          scope.port != status['port']) {
        _unknown();
      }
      return RemoteAdminV2Active._(status['interfaceName'] as String, scope);
    } catch (_) {
      _unknown();
    }
  }
  const RemoteAdminV2Active._(this.interfaceName, this.scope);
  final String interfaceName;
  final RemoteScope scope;
}
