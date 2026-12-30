import 'dart:convert';

import 'package:flutter/services.dart';

import 'remote_contract.dart';

const _keys = {
  'version',
  'endpoint',
  'tlsFingerprint',
  'runtimeId',
  'journalId',
  'actorId',
  'role',
  'createdAt',
  'expiresAt',
  'token',
};
const _maxSafeInteger = 9007199254740991;
const _lifetimeMs = 86400000;
const _codes = {
  'invalid_input',
  'expired',
  'corrupt',
  'conflict',
  'locked',
  'unavailable',
  'storage_denied',
};
const _stages = {
  'metadata_status',
  'metadata_shape',
  'metadata_profile',
  'single_status',
  'single_shape',
  'single_profile',
  'metadata_changed',
  'record_decode',
  'record_time',
  'add_status',
  'sync_missing',
  'sync_invalid',
  'sync_unsupported_type',
  'sync_nonzero',
  'sync_unexpected',
  'accessibility_mismatch',
};
bool isSafeRemoteCredentialStage(String stage) => _stages.contains(stage);

final _tokenPattern = RegExp(r'[A-Za-z0-9_-]{43}');

bool isSafeRemoteCredentialErrorCode(String code) => _codes.contains(code);

final class RemoteCredentialException implements Exception {
  const RemoteCredentialException(this.code, {this.stage});
  final String code;
  final String? stage;
  @override
  String toString() =>
      'Remote credentials: ${_codes.contains(code) ? code : 'storage_denied'}';
}

Never _denied(String code) => throw RemoteCredentialException(code);
bool _time(Object? value) =>
    value is int && value > 0 && value <= _maxSafeInteger;
bool _secret(Object? value) {
  if (value is! String ||
      _tokenPattern.matchAsPrefix(value)?.end != value.length) {
    return false;
  }
  try {
    return base64Url.encode(base64Url.decode('$value=')).replaceAll('=', '') ==
        value;
  } on FormatException {
    return false;
  }
}

int _clock() => DateTime.now().millisecondsSinceEpoch;

/// Exact, immutable single-enrollment record. The opaque token is intentionally
/// only exposed to the injected credential-store boundary and explicit session
/// restore; never stringify it, and never persist it outside native Keychain.
final class RemoteCredentialRecord {
  factory RemoteCredentialRecord.fromJson(
    Map<String, dynamic> value, {
    required int now,
  }) {
    if (value.length != _keys.length ||
        !value.keys.every(_keys.contains) ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['role'] != 'approver' ||
        !isRemoteActorId(value['actorId']) ||
        !_secret(value['token']) ||
        !_time(value['createdAt']) ||
        !_time(value['expiresAt'])) {
      _denied('corrupt');
    }
    final created = value['createdAt'] as int,
        expires = value['expiresAt'] as int;
    if (expires - created != _lifetimeMs) _denied('corrupt');
    final RemoteScope scope;
    try {
      scope = RemoteScope.fromJson({
        for (final key in [
          'endpoint',
          'tlsFingerprint',
          'runtimeId',
          'journalId',
        ])
          key: value[key],
      });
    } on FormatException {
      _denied('corrupt');
    }
    if (!_time(now) || created > now || expires <= now) _denied('expired');
    return RemoteCredentialRecord._(
      scope,
      value['actorId'] as String,
      created,
      expires,
      value['token'] as String,
    );
  }
  const RemoteCredentialRecord._(
    this.scope,
    this.actorId,
    this.createdAt,
    this.expiresAt,
    this.token,
  );
  final RemoteScope scope;
  final String actorId;
  final int createdAt, expiresAt;
  final String token;
  bool isLiveAt(int now) =>
      _time(now) &&
      createdAt <= now &&
      now < expiresAt &&
      expiresAt - createdAt == _lifetimeMs;
  Map<String, dynamic> toJson() => {
    'version': 1,
    ...scope.toJson(),
    'actorId': actorId,
    'role': 'approver',
    'createdAt': createdAt,
    'expiresAt': expiresAt,
    'token': token,
  };
}

abstract interface class RemoteCredentialsStore {
  Future<RemoteCredentialRecord?> load();
  Future<void> save(RemoteCredentialRecord record);
  Future<void> forget({required bool confirm});
}

/// Keychain MethodChannel adapter. It never looks for a local token file,
/// automatically loads/saves/forgets, or accepts unexpected native values.
final class NativeRemoteCredentials implements RemoteCredentialsStore {
  NativeRemoteCredentials({
    this.channel = const MethodChannel('axis/remote-credentials'),
    int Function()? now,
  }) : _now = now ?? _clock;
  final MethodChannel channel;
  final int Function() _now;
  Future<Object?> _call(String method, Object? arguments) async {
    try {
      return await channel.invokeMethod<Object?>(method, arguments);
    } on PlatformException catch (error) {
      final stage = error.details;
      throw RemoteCredentialException(
        _codes.contains(error.code) ? error.code : 'storage_denied',
        stage:
            _codes.contains(error.code) &&
                stage is String &&
                _stages.contains(stage)
            ? stage
            : null,
      );
    } on MissingPluginException {
      _denied('unavailable');
    } catch (_) {
      _denied('storage_denied');
    }
  }

  int _currentTime() {
    try {
      final now = _now();
      if (_time(now)) return now;
    } catch (_) {}
    _denied('storage_denied');
  }

  @override
  Future<RemoteCredentialRecord?> load() async {
    final raw = await _call('load', null);
    if (raw == null) return null;
    if (raw is! Map ||
        raw.length != _keys.length ||
        !raw.keys.every((key) => key is String && _keys.contains(key))) {
      _denied('corrupt');
    }
    return RemoteCredentialRecord.fromJson({
      for (final entry in raw.entries) entry.key as String: entry.value,
    }, now: _currentTime());
  }

  @override
  Future<void> save(RemoteCredentialRecord record) async {
    if (!record.isLiveAt(_currentTime())) _denied('expired');
    // Native owns atomic same-record idempotency and conflict detection. Never
    // replace a conflicting existing record, nor clear it automatically.
    if (await _call('save', {'record': record.toJson()}) != null) {
      _denied('storage_denied');
    }
  }

  @override
  Future<void> forget({required bool confirm}) async {
    if (!confirm) _denied('invalid_input');
    if (await _call('forget', {'confirm': true}) != null) {
      _denied('storage_denied');
    }
  }
}
