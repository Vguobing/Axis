// Isolated recovery-v2 fixture metadata only. No production outbox channel,
// token, provider response, amount, key, native reference or account name.
import 'dart:convert';

import 'package:crypto/crypto.dart';

typedef RecoveryJson = Map<String, dynamic>;
typedef RecoveryStableScope = ({String runtimeId, String journalId});
const _max = 9007199254740991;
const _maxTime = 8640000000000000 - 35000;
final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);
bool recoveryMatch(Object? value, RegExp pattern) =>
    value is String && pattern.firstMatch(value)?.group(0) == value;
bool recoveryHex(Object? value) =>
    recoveryMatch(value, RegExp(r'^[a-f0-9]{64}$'));
bool recoveryUuid(Object? value) => recoveryMatch(value, _uuid);
bool recoveryAccount(Object? value) =>
    value is String &&
    value.startsWith('account-') &&
    recoveryUuid(value.substring(8));
bool recoveryEpoch(Object? value) => value is int && value > 0 && value <= _max;
bool recoveryTime(Object? value) =>
    value is int && value > 0 && value <= _maxTime;
bool recoveryScopeValid(RecoveryStableScope s) =>
    recoveryHex(s.runtimeId) && recoveryHex(s.journalId);
Never recoveryInvalid() =>
    throw const FormatException('Invalid provider recovery fixture metadata');
RecoveryJson recoveryExact(Object? x, List<String> keys) {
  if (x is! RecoveryJson ||
      x.length != keys.length ||
      !keys.every(x.containsKey)) {
    recoveryInvalid();
  }
  return x;
}

enum ProviderRecoveryOperation {
  addBegin('add_begin', 'begin', ['provider', 'intentId']),
  bindingComplete('binding_complete', 'add', [
    'accountRef',
    'expectedEpoch',
    'attemptId',
    'authorizationExpiresAt',
    'intentId',
  ]),
  attemptCancel('attempt_cancel', 'cancel', [
    'accountRef',
    'expectedEpoch',
    'attemptId',
    'intentId',
  ]),
  reauthorizeBegin('reauthorize_begin', 'reauthorize', [
    'accountRef',
    'expectedEpoch',
    'intentId',
  ]),
  disable('disable', 'disable', ['accountRef', 'expectedEpoch', 'intentId']),
  revoke('revoke', 'revoke', ['accountRef', 'expectedEpoch', 'intentId']);

  const ProviderRecoveryOperation(this.wire, this.action, this.fields);
  final String wire, action;
  final List<String> fields;
  static ProviderRecoveryOperation parse(Object? x) {
    for (final v in values) {
      if (v.wire == x) return v;
    }
    return recoveryInvalid();
  }
}

final class ProviderRecoveryEntry {
  final RecoveryStableScope scope;
  final ProviderRecoveryOperation operation;
  final RecoveryJson binding;
  final int createdAt;
  final String digest;
  String get intentId => binding['intentId'] as String;
  const ProviderRecoveryEntry._(
    this.scope,
    this.operation,
    this.binding,
    this.createdAt,
    this.digest,
  );
  factory ProviderRecoveryEntry.create(
    RecoveryStableScope scope,
    ProviderRecoveryOperation operation,
    RecoveryJson binding, {
    required int createdAt,
  }) {
    final b = recoveryExact(binding, operation.fields);
    if (!recoveryScopeValid(scope) ||
        !recoveryTime(createdAt) ||
        !recoveryUuid(b['intentId']) ||
        (operation == ProviderRecoveryOperation.addBegin
            ? b['provider'] != 'deepseek'
            : !recoveryAccount(b['accountRef']) ||
                  !recoveryEpoch(b['expectedEpoch'])) ||
        ([
              ProviderRecoveryOperation.bindingComplete,
              ProviderRecoveryOperation.attemptCancel,
            ].contains(operation) &&
            !recoveryUuid(b['attemptId'])) ||
        (operation == ProviderRecoveryOperation.bindingComplete &&
            !recoveryTime(b['authorizationExpiresAt']))) {
      recoveryInvalid();
    }
    final ordered = Map<String, dynamic>.unmodifiable({
      for (final k in operation.fields) k: b[k],
    });
    final digest = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              'axis/provider-account-recovery/v2',
              'host-admin',
              scope.runtimeId,
              scope.journalId,
              operation.wire,
              operation.fields.map((k) => ordered[k]).toList(),
            ]),
          ),
        )
        .toString();
    return ProviderRecoveryEntry._(
      scope,
      operation,
      ordered,
      createdAt,
      digest,
    );
  }
  RecoveryJson get json => {
    'version': 2,
    'actorId': 'host-admin',
    'runtimeId': scope.runtimeId,
    'journalId': scope.journalId,
    'operation': operation.wire,
    'binding': binding,
    'createdAt': createdAt,
    'digest': digest,
  };
  String encode() => jsonEncode(json);
  factory ProviderRecoveryEntry.decode(String text) {
    if (text.isEmpty || utf8.encode(text).length > 2048) recoveryInvalid();
    final p = recoveryExact(jsonDecode(text), [
      'version',
      'actorId',
      'runtimeId',
      'journalId',
      'operation',
      'binding',
      'createdAt',
      'digest',
    ]);
    if (p['version'] is! int ||
        p['version'] != 2 ||
        p['actorId'] != 'host-admin' ||
        p['runtimeId'] is! String ||
        p['journalId'] is! String ||
        p['createdAt'] is! int) {
      recoveryInvalid();
    }
    final op = ProviderRecoveryOperation.parse(p['operation']);
    final result = ProviderRecoveryEntry.create(
      (runtimeId: p['runtimeId'], journalId: p['journalId']),
      op,
      recoveryExact(p['binding'], op.fields),
      createdAt: p['createdAt'],
    );
    if (result.digest != p['digest'] || result.encode() != text) {
      recoveryInvalid();
    }
    return result;
  }
  RecoveryJson get mutationParams => {
    'actorId': 'host-admin',
    if (operation == ProviderRecoveryOperation.addBegin) 'provider': 'deepseek',
    if (binding.containsKey('accountRef')) 'accountRef': binding['accountRef'],
    if (binding.containsKey('expectedEpoch'))
      'credentialEpoch': binding['expectedEpoch'],
    if (binding.containsKey('attemptId')) 'attemptId': binding['attemptId'],
    if (binding.containsKey('authorizationExpiresAt'))
      'authorizationExpiresAt': binding['authorizationExpiresAt'],
    'intentId': intentId,
    'confirm': true,
  };
  RecoveryJson get lookupParams => {
    'actorId': 'host-admin',
    'operation': operation.wire,
    'binding': binding,
  };
}

enum ProviderRecoveryDisposition { unknown, confirmed, rejected }

/// A store implementation MUST commit exact immutable entry atomically and
/// durably before returning from put, deny duplicate/another unresolved
/// intent, and persist a terminal tombstone on terminalize. No startup replay.
abstract interface class ProviderRecoveryOutboxStore {
  Future<List<ProviderRecoveryEntry>> pending();
  Future<void> put(ProviderRecoveryEntry entry);
  Future<void> terminalize(
    ProviderRecoveryEntry entry,
    ProviderRecoveryDisposition terminal,
  );
}
