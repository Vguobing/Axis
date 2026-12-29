// Separate remote approver outbox. The Mac host-admin schema is unchanged.
// This module contains only binding metadata; never persists message/secret.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'remote_session.dart';

const _scopeKeys = {
  'endpoint',
  'tlsFingerprint',
  'runtimeId',
  'journalId',
  'actorId',
};
const _entryKeys = {
  'version',
  ..._scopeKeys,
  'kind',
  'target',
  'digest',
  'requestId',
  'createdAt',
};
final _id = RegExp(r'[a-zA-Z0-9-]{1,128}');
final _key = RegExp(r'[0-9a-f]{48}');
final _digest = RegExp(r'[0-9a-f]{64}');
final _trimJs = RegExp(
  r'^[\u0009-\u000d\u0020\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]+|[\u0009-\u000d\u0020\u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff]+$',
);
final _badText = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');
bool _exact(RegExp pattern, Object? value) =>
    value is String && pattern.matchAsPrefix(value)?.end == value.length;
bool _keys(Object? value, Set<String> keys) =>
    value is Map &&
    value.length == keys.length &&
    value.keys.every(keys.contains);
bool _time(Object? value) =>
    value is int && value > 0 && value <= 9007199254740991;

final class RemoteOutboxException implements Exception {
  const RemoteOutboxException(this.code);
  final String code;
  @override
  String toString() =>
      'Remote outbox: ${_localErrorCodes.contains(code) ? code : 'outbox_storage'}';
}

const _localErrorCodes = {
  ..._safeErrors,
  'actor_unverified',
  'busy',
  'pending_original',
  'consent_required',
  'outcome_unknown',
};
Never _fail(String code) => throw RemoteOutboxException(code);
Never _invalid() => _fail('outbox_invalid');

/// Match the authoritative server's ECMAScript String.trim() and JSON string
/// digest, not an arbitrary UI normalization. Disallow malformed UTF-16.
String normalizeRemoteMessage(String text) {
  if (text.length > 2000 || _badText.hasMatch(text)) _invalid();
  final units = text.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final c = units[i];
    if (c >= 0xd800 && c <= 0xdbff) {
      if (++i == units.length || units[i] < 0xdc00 || units[i] > 0xdfff) {
        _invalid();
      }
    } else if (c >= 0xdc00 && c <= 0xdfff) {
      _invalid();
    }
  }
  final normalized = text.replaceAll(_trimJs, '');
  if (normalized.isEmpty || normalized.trim().isEmpty) _invalid();
  return normalized;
}

String remoteMessageDigest(String normalized) =>
    sha256.convert(utf8.encode(jsonEncode(normalized))).toString();

final class RemoteOutboxScope {
  factory RemoteOutboxScope(RemoteScope scope, String actorId) {
    try {
      RemoteScope.fromJson(scope.toJson());
    } catch (_) {
      _invalid();
    }
    if (!isRemoteActorId(actorId)) _invalid();
    return RemoteOutboxScope._(scope, actorId);
  }
  const RemoteOutboxScope._(this.scope, this.actorId);
  final RemoteScope scope;
  final String actorId;
  factory RemoteOutboxScope.fromJson(Map<dynamic, dynamic> data) {
    if (!_keys(data, _scopeKeys) || data['actorId'] is! String) _invalid();
    try {
      return RemoteOutboxScope(
        RemoteScope.fromJson({
          for (final k in _scopeKeys)
            if (k != 'actorId') k: data[k],
        }),
        data['actorId'] as String,
      );
    } catch (_) {
      _invalid();
    }
  }
  Map<String, dynamic> toJson() => {...scope.toJson(), 'actorId': actorId};
  @override
  bool operator ==(Object other) =>
      other is RemoteOutboxScope &&
      scope == other.scope &&
      actorId == other.actorId;
  @override
  int get hashCode => Object.hash(scope, actorId);
}

enum RemoteOutboxKind { message, decision }

final class RemoteOutboxEntry {
  factory RemoteOutboxEntry({
    required RemoteOutboxScope scope,
    required RemoteOutboxKind kind,
    required String target,
    required String digest,
    required String requestId,
    required int createdAt,
    int? revision,
    String? choice,
  }) {
    if (!_exact(_id, target) ||
        !_exact(_key, requestId) ||
        !_exact(_digest, digest) ||
        !_time(createdAt) ||
        (kind == RemoteOutboxKind.decision
            ? !_time(revision) || !const ['approve', 'reject'].contains(choice)
            : revision != null || choice != null)) {
      _invalid();
    }
    return RemoteOutboxEntry._(
      scope,
      kind,
      target,
      digest,
      requestId,
      createdAt,
      revision,
      choice,
    );
  }
  const RemoteOutboxEntry._(
    this.scope,
    this.kind,
    this.target,
    this.digest,
    this.requestId,
    this.createdAt,
    this.revision,
    this.choice,
  );
  final RemoteOutboxScope scope;
  final RemoteOutboxKind kind;
  final String target, digest, requestId;
  final int createdAt;
  final int? revision;
  final String? choice;
  factory RemoteOutboxEntry.fromJson(Map<dynamic, dynamic> data) {
    final kind = switch (data['kind']) {
      'message' => RemoteOutboxKind.message,
      'decision' => RemoteOutboxKind.decision,
      _ => _invalid(),
    };
    if (!_keys(
          data,
          kind == RemoteOutboxKind.decision
              ? {..._entryKeys, 'revision', 'choice'}
              : _entryKeys,
        ) ||
        data['version'] is! int ||
        data['version'] != 1 ||
        data['target'] is! String ||
        data['digest'] is! String ||
        data['requestId'] is! String ||
        data['createdAt'] is! int ||
        (kind == RemoteOutboxKind.decision &&
            (data['revision'] is! int || data['choice'] is! String))) {
      _invalid();
    }
    return RemoteOutboxEntry(
      scope: RemoteOutboxScope.fromJson({
        for (final k in _scopeKeys) k: data[k],
      }),
      kind: kind,
      target: data['target'] as String,
      digest: data['digest'] as String,
      requestId: data['requestId'] as String,
      createdAt: data['createdAt'] as int,
      revision: data['revision'] as int?,
      choice: data['choice'] as String?,
    );
  }
  Map<String, dynamic> toJson() => {
    'version': 1,
    ...scope.toJson(),
    'kind': kind.name,
    'target': target,
    'digest': digest,
    'requestId': requestId,
    'createdAt': createdAt,
    if (kind == RemoteOutboxKind.decision) 'revision': revision,
    if (kind == RemoteOutboxKind.decision) 'choice': choice,
  };
  Map<String, dynamic> get lookup => kind == RemoteOutboxKind.message
      ? {
          'type': 'workspace',
          'requestId': requestId,
          'kind': 'message',
          'target': target,
          'digest': digest,
        }
      : {
          'type': 'decision',
          'decisionId': requestId,
          'actionId': target,
          'revision': revision,
          'digest': digest,
          'choice': choice,
        };
  bool sameBinding(RemoteOutboxEntry other) =>
      scope == other.scope &&
      kind == other.kind &&
      target == other.target &&
      digest == other.digest &&
      requestId == other.requestId &&
      revision == other.revision &&
      choice == other.choice;
  @override
  bool operator ==(Object other) =>
      other is RemoteOutboxEntry &&
      sameBinding(other) &&
      createdAt == other.createdAt;
  @override
  int get hashCode => Object.hash(
    scope,
    kind,
    target,
    digest,
    requestId,
    createdAt,
    revision,
    choice,
  );
}

abstract interface class RemoteOutboxStore {
  Future<List<RemoteOutboxEntry>> list(RemoteOutboxScope scope);
  Future<void> put(RemoteOutboxEntry entry);
  Future<void> remove(RemoteOutboxEntry entry);
}

const _safeErrors = {
  'outbox_invalid',
  'outbox_conflict',
  'outbox_full',
  'outbox_storage',
};

final class NativeRemoteOutboxStore implements RemoteOutboxStore {
  const NativeRemoteOutboxStore([
    this.channel = const MethodChannel('axis/remote-outbox'),
  ]);
  final MethodChannel channel;
  Future<Object?> _call(String method, Map<String, dynamic> args) async {
    try {
      return await channel.invokeMethod<Object?>(method, args);
    } on PlatformException catch (e) {
      _fail(_safeErrors.contains(e.code) ? e.code : 'outbox_storage');
    } catch (_) {
      _fail('outbox_storage');
    }
  }

  @override
  Future<List<RemoteOutboxEntry>> list(RemoteOutboxScope scope) async {
    final response = await _call('list', {'scope': scope.toJson()});
    if (response is! List || response.length > 128) _fail('outbox_storage');
    final entries = <RemoteOutboxEntry>[];
    final keys = <String>{};
    for (final raw in response) {
      if (raw is! Map) _fail('outbox_storage');
      final entry = RemoteOutboxEntry.fromJson(raw);
      if (entry.scope != scope || !keys.add(entry.requestId)) {
        _fail('outbox_conflict');
      }
      entries.add(entry);
    }
    return List.unmodifiable(entries);
  }

  Future<void> _change(String method, RemoteOutboxEntry entry) async {
    if (await _call(method, {'entry': entry.toJson()}) != null) {
      _fail('outbox_storage');
    }
  }

  @override
  Future<void> put(RemoteOutboxEntry entry) => _change('put', entry);
  @override
  Future<void> remove(RemoteOutboxEntry entry) => _change('remove', entry);
}

enum RemoteDurableStatus { committed, rejected, notRecorded, conflict }

final class RemoteDurableResult {
  const RemoteDurableResult(
    this.status,
    this.response, {
    required this.pendingMetadata,
  });
  final RemoteDurableStatus status;
  final RemoteResponse response;

  /// True if the original metadata remains, including after known commit
  /// with a failed cleanup. Never turn a verified commit into a failure.
  final bool pendingMetadata;
}

/// Isolated caller for the remote session. All future real remote UI writes
/// must pass this gate (never raw RemoteSession.request). No auto-send at boot,
/// no automatic retry: an explicit user action is required for each call.
final class RemoteDurableSession {
  RemoteDurableSession({
    required this.session,
    required this.store,
    int Function()? now,
    this.storageTimeout = const Duration(seconds: 7),
  }) : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch) {
    if (storageTimeout.inMilliseconds < 1 || storageTimeout.inSeconds > 30) {
      _invalid();
    }
  }
  final RemoteSession session;
  final RemoteOutboxStore store;
  final Duration storageTimeout;
  final int Function() _now;
  bool _busy = false;
  RemoteOutboxScope _scope() {
    final actor = session.actorId;
    if (!session.isActorVerified || session.isClosed || actor == null) {
      _fail('actor_unverified');
    }
    return RemoteOutboxScope(session.scope, actor);
  }

  void _check(RemoteOutboxScope expected) {
    if (_scope() != expected) _fail('outbox_conflict');
  }

  Future<T> _run<T>(Future<T> Function(RemoteOutboxScope) action) async {
    if (_busy || session.isBusy) _fail('busy');
    final scope = _scope();
    _busy = true;
    try {
      return await action(scope);
    } finally {
      _busy = false;
    }
  }

  Future<List<RemoteOutboxEntry>> _list(RemoteOutboxScope scope) async {
    try {
      final entries = await store.list(scope).timeout(storageTimeout);
      _check(scope);
      final ids = <String>{};
      if (entries.length > 128 ||
          entries.any((e) => e.scope != scope || !ids.add(e.requestId))) {
        _fail('outbox_conflict');
      }
      return List.unmodifiable(entries);
    } on RemoteOutboxException catch (e) {
      _fail(_localErrorCodes.contains(e.code) ? e.code : 'outbox_storage');
    } catch (_) {
      _fail('outbox_storage');
    }
  }

  Future<List<RemoteOutboxEntry>> pending() => _run(_list);
  Future<void> _put(RemoteOutboxEntry entry) async {
    try {
      await store.put(entry).timeout(storageTimeout);
    } on RemoteOutboxException catch (e) {
      _fail(_localErrorCodes.contains(e.code) ? e.code : 'outbox_storage');
    } catch (_) {
      _fail('outbox_storage');
    }
    _check(entry.scope);
  }

  Future<bool> _cleanup(RemoteOutboxEntry entry) async {
    try {
      // Removal is permitted only after an exact authoritative receipt or
      // a first definite rejection. The session may have closed immediately
      // after receipt; native still compares the complete stored entry.
      await store.remove(entry).timeout(storageTimeout);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<RemoteDurableResult> _submit(
    RemoteOutboxEntry entry,
    String? normalized, {
    bool priorUnknown = false,
  }) async {
    _check(entry.scope);
    // From this boundary onward ANY exception may mean a host commit. Retain
    // metadata and do not use exception text/status to invent success/failure.
    final RemoteResponse response;
    try {
      response = await session.request(
        'POST',
        entry.kind == RemoteOutboxKind.message
            ? '/api/sessions/${entry.target}/messages'
            : '/api/actions/${entry.target}/decisions',
        data: entry.kind == RemoteOutboxKind.message
            ? {'requestId': entry.requestId, 'body': normalized}
            : {
                'decisionId': entry.requestId,
                'revision': entry.revision,
                'digest': entry.digest,
                'choice': entry.choice,
              },
      );
    } catch (_) {
      _fail('outcome_unknown');
    }
    if (response.status ==
        (entry.kind == RemoteOutboxKind.message ? 201 : 200)) {
      // RemoteSession has already validated exact typed authority receipt.
      return RemoteDurableResult(
        RemoteDurableStatus.committed,
        response,
        pendingMetadata: !await _cleanup(entry),
      );
    }
    // A first definite host 4xx means this submission was rejected. A later
    // refusal after prior uncertainty cannot establish the original outcome.
    if (priorUnknown || response.status < 400 || response.status > 499) {
      _fail('outcome_unknown');
    }
    return RemoteDurableResult(
      RemoteDurableStatus.rejected,
      response,
      pendingMetadata: !await _cleanup(entry),
    );
  }

  Future<void> _newEntry(RemoteOutboxEntry entry) async {
    final existing = await _list(entry.scope);
    if (existing.any(
      (e) =>
          e.requestId == entry.requestId ||
          (e.kind == entry.kind && e.target == entry.target),
    )) {
      _fail('pending_original');
    }
    if (existing.length >= 128) _fail('outbox_full');
    await _put(entry);
  }

  Future<RemoteDurableResult> sendMessage({
    required String target,
    required String requestId,
    required String text,
  }) {
    final body = normalizeRemoteMessage(text);
    return _run((scope) async {
      final entry = RemoteOutboxEntry(
        scope: scope,
        kind: RemoteOutboxKind.message,
        target: target,
        digest: remoteMessageDigest(body),
        requestId: requestId,
        createdAt: _now(),
      );
      await _newEntry(entry);
      return _submit(entry, body);
    });
  }

  Future<RemoteDurableResult> decide({
    required String target,
    required String requestId,
    required int revision,
    required String digest,
    required String choice,
  }) => _run((scope) async {
    final entry = RemoteOutboxEntry(
      scope: scope,
      kind: RemoteOutboxKind.decision,
      target: target,
      digest: digest,
      requestId: requestId,
      createdAt: _now(),
      revision: revision,
      choice: choice,
    );
    await _newEntry(entry);
    return _submit(entry, null);
  });
  Future<void> _requirePending(
    RemoteOutboxScope scope,
    RemoteOutboxEntry entry,
  ) async {
    if (entry.scope != scope || !(await _list(scope)).contains(entry)) {
      _fail('outbox_conflict');
    }
  }

  Future<RemoteDurableResult> _lookup(RemoteOutboxEntry entry) async {
    _check(entry.scope);
    final RemoteResponse response;
    try {
      response = await session.request(
        'POST',
        '/api/recovery/lookup',
        data: entry.lookup,
      );
    } catch (_) {
      _fail('outcome_unknown');
    }
    if (response.status != 200) {
      // Rejection of the lookup is NOT rejection of the original operation.
      _fail('outcome_unknown');
    }
    return switch (response.body['state']) {
      'committed' => RemoteDurableResult(
        RemoteDurableStatus.committed,
        response,
        pendingMetadata: !await _cleanup(entry),
      ),
      'not_recorded' => RemoteDurableResult(
        RemoteDurableStatus.notRecorded,
        response,
        pendingMetadata: true,
      ),
      'conflict' => RemoteDurableResult(
        RemoteDurableStatus.conflict,
        response,
        pendingMetadata: true,
      ),
      _ => _fail('outcome_unknown'),
    };
  }

  Future<RemoteDurableResult> recover(RemoteOutboxEntry entry) =>
      _run((scope) async {
        await _requirePending(scope, entry);
        return _lookup(entry);
      });

  /// Deliberately explicit reattempt of the original only. Recheck original
  /// receipt first; only not_recorded + exact payload + user confirmation
  /// permits one submission of the same key, never a different key.
  Future<RemoteDurableResult> retryOriginal(
    RemoteOutboxEntry entry, {
    required bool confirmedOriginal,
    String? messageText,
  }) {
    if (!confirmedOriginal) _fail('consent_required');
    final body = messageText == null
        ? null
        : normalizeRemoteMessage(messageText);
    if (entry.kind == RemoteOutboxKind.message
        ? body == null || remoteMessageDigest(body) != entry.digest
        : body != null) {
      _fail('outbox_conflict');
    }
    return _run((scope) async {
      await _requirePending(scope, entry);
      final observed = await _lookup(entry);
      if (observed.status != RemoteDurableStatus.notRecorded) return observed;
      await _requirePending(scope, entry);
      await _put(entry);
      return _submit(entry, body, priorUnknown: true);
    });
  }
}
