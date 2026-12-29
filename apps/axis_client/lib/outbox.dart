// A durable metadata-only outbox. It contains no message text, project
// names, credentials or arbitrary request payloads. The original workspace
// input must be re-entered by the user and match the recorded digest.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

const _maxSafeInteger = 9007199254740991;
final _hex64 = RegExp(r'^[0-9a-f]{64}$');
final _hex48 = RegExp(r'^[0-9a-f]{48}$');
final _target = RegExp(r'^[a-zA-Z0-9-]{1,128}$');

bool _matchesEntire(RegExp pattern, String value) =>
    pattern.matchAsPrefix(value)?.end == value.length;

bool _positiveInt(Object? value) =>
    value is int && value > 0 && value <= _maxSafeInteger;

Never _invalid() => throw const FormatException('Invalid outbox metadata');

enum OutboxKind {
  project('project'),
  session('session'),
  message('message'),
  demoApproval('demo_approval'),
  decision('decision');

  const OutboxKind(this.wireName);
  final String wireName;

  static OutboxKind fromWire(Object? value) {
    for (final kind in values) {
      if (kind.wireName == value) return kind;
    }
    return _invalid();
  }

  bool get requiresText =>
      this == OutboxKind.project ||
      this == OutboxKind.session ||
      this == OutboxKind.message;
}

final class OutboxScope {
  factory OutboxScope({
    required String runtimeId,
    required String journalId,
    String actorId = 'host-admin',
  }) {
    if (!_matchesEntire(_hex64, runtimeId) ||
        !_matchesEntire(_hex64, journalId) ||
        actorId != 'host-admin') {
      _invalid();
    }
    return OutboxScope._(runtimeId, journalId, actorId);
  }

  const OutboxScope._(this.runtimeId, this.journalId, this.actorId);

  final String runtimeId, journalId, actorId;

  @override
  bool operator ==(Object other) =>
      other is OutboxScope &&
      runtimeId == other.runtimeId &&
      journalId == other.journalId &&
      actorId == other.actorId;

  @override
  int get hashCode => Object.hash(runtimeId, journalId, actorId);
}

// Match Node's SHA-256 of JSON.stringify(workspace payload). The caller
// supplies the normalized payload (e.g. the already trimmed message).
String outboxPayloadDigest(Object? payload) =>
    sha256.convert(utf8.encode(jsonEncode(payload))).toString();

final class OutboxEntry {
  factory OutboxEntry({
    required OutboxScope scope,
    required OutboxKind kind,
    required String target,
    required String digest,
    required String requestId,
    required int createdAt,
    int? revision,
    String? choice,
  }) {
    if (!_matchesEntire(_hex64, digest) ||
        !_matchesEntire(_hex48, requestId) ||
        !_positiveInt(createdAt) ||
        (kind == OutboxKind.project
            ? target.isNotEmpty
            : !_matchesEntire(_target, target)) ||
        (kind == OutboxKind.decision
            ? !_positiveInt(revision) ||
                  !const ['approve', 'reject'].contains(choice)
            : revision != null || choice != null)) {
      _invalid();
    }
    return OutboxEntry._(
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

  const OutboxEntry._(
    this.scope,
    this.kind,
    this.target,
    this.digest,
    this.requestId,
    this.createdAt,
    this.revision,
    this.choice,
  );

  static const version = 1;
  final OutboxScope scope;
  final OutboxKind kind;
  final String target, digest, requestId;
  final int createdAt;
  final int? revision;
  final String? choice;

  factory OutboxEntry.fromJson(Map<String, dynamic> json) {
    const baseKeys = {
      'version',
      'runtimeId',
      'journalId',
      'actorId',
      'kind',
      'target',
      'digest',
      'requestId',
      'createdAt',
    };
    final kind = OutboxKind.fromWire(json['kind']);
    final keys = kind == OutboxKind.decision
        ? {...baseKeys, 'revision', 'choice'}
        : baseKeys;
    if (json.length != keys.length ||
        !json.keys.every(keys.contains) ||
        json['version'] is! int ||
        json['version'] != version ||
        json['runtimeId'] is! String ||
        json['journalId'] is! String ||
        json['actorId'] is! String ||
        json['target'] is! String ||
        json['digest'] is! String ||
        json['requestId'] is! String ||
        json['createdAt'] is! int ||
        (kind == OutboxKind.decision &&
            (json['revision'] is! int || json['choice'] is! String))) {
      _invalid();
    }
    return OutboxEntry(
      scope: OutboxScope(
        runtimeId: json['runtimeId'] as String,
        journalId: json['journalId'] as String,
        actorId: json['actorId'] as String,
      ),
      kind: kind,
      target: json['target'] as String,
      digest: json['digest'] as String,
      requestId: json['requestId'] as String,
      createdAt: json['createdAt'] as int,
      revision: json['revision'] as int?,
      choice: json['choice'] as String?,
    );
  }

  factory OutboxEntry.decode(String encoded) {
    // Metadata only, bounded and canonical ASCII values. JSON permits
    // duplicate object keys; jsonDecode silently collapses them. After
    // shape/type validation, re-encoding the decoded insertion order must
    // equal the input with JSON whitespace removed. This detects duplicates
    // and disallows escaped/non-canonical representations of allowed ASCII.
    // Arbitrary key ordering from the native bridge is accepted.
    if (utf8.encode(encoded).length > 4096) _invalid();
    Object? decoded;
    try {
      decoded = jsonDecode(encoded);
    } on FormatException {
      return _invalid();
    }
    if (decoded is! Map<String, dynamic>) return _invalid();
    final entry = OutboxEntry.fromJson(decoded);
    if (encoded.replaceAll(RegExp(r'[ \r\n\t]'), '') != jsonEncode(decoded)) {
      return _invalid();
    }
    return entry;
  }

  // Stable insertion order for Dart -> native. Native may canonicalize
  // JSON key ordering; exact matching is by all fields, not raw key order.
  Map<String, dynamic> toJson() => {
    'version': version,
    'runtimeId': scope.runtimeId,
    'journalId': scope.journalId,
    'actorId': scope.actorId,
    'kind': kind.wireName,
    'target': target,
    'digest': digest,
    'requestId': requestId,
    'createdAt': createdAt,
    if (kind == OutboxKind.decision) 'revision': revision,
    if (kind == OutboxKind.decision) 'choice': choice,
  };

  String encode() => jsonEncode(toJson());

  // Logical retry binding. The original timestamp is not part of the
  // authoritative host request; native put/remove uses exact metadata.
  bool sameBinding(OutboxEntry other) =>
      scope == other.scope &&
      kind == other.kind &&
      target == other.target &&
      digest == other.digest &&
      requestId == other.requestId &&
      revision == other.revision &&
      choice == other.choice;

  bool matchesPayload(Object? payload) =>
      kind != OutboxKind.decision && outboxPayloadDigest(payload) == digest;

  @override
  bool operator ==(Object other) =>
      other is OutboxEntry &&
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

abstract interface class OutboxStore {
  Future<List<OutboxEntry>> list();
  Future<void> put(OutboxEntry entry);
  Future<void> remove(OutboxEntry entry);
}

final class NativeOutboxStore implements OutboxStore {
  const NativeOutboxStore([this.channel = const MethodChannel('axis/outbox')]);
  final MethodChannel channel;

  @override
  Future<List<OutboxEntry>> list() async {
    final raw = await channel.invokeMethod<Object?>('list');
    if (raw is! List || raw.length > 128) return _invalid();
    final ids = <String>{};
    final result = <OutboxEntry>[];
    for (final value in raw) {
      if (value is! String) return _invalid();
      final entry = OutboxEntry.decode(value);
      // Duplicate idempotency identifiers are ambiguous and must not lead
      // to picking either entry, even if their scopes/bindings differ.
      if (!ids.add(entry.requestId)) return _invalid();
      result.add(entry);
    }
    return List.unmodifiable(result);
  }

  @override
  Future<void> put(OutboxEntry entry) => _change('put', entry);

  @override
  Future<void> remove(OutboxEntry entry) => _change('remove', entry);

  Future<void> _change(String method, OutboxEntry entry) async {
    final reply = await channel.invokeMethod<Object?>(method, {
      'entry': entry.encode(),
    });
    if (reply != true) {
      throw const FormatException('Outbox storage did not confirm operation');
    }
  }
}
