// Local catalogue observation only. No inferred account, quota, or execution.
import 'dart:convert';

typedef LocalInventoryScope = ({
  String runtimeId,
  String instanceId,
  int port,
  String journalId,
});

enum LocalInventoryState { unknown, fresh, stale }

final class LocalModelCandidate {
  const LocalModelCandidate._(this.name, this.sizeBytes);
  final String name;
  final int sizeBytes;
}

final class LocalModelInventory {
  const LocalModelInventory._({
    required this.state,
    required this.observedAt,
    required this.lastAttemptAt,
    required this.refreshing,
    required this.reason,
    required this.models,
    required this.listed,
    required this.excluded,
  });
  final LocalInventoryState state;
  final int? observedAt, lastAttemptAt, listed, excluded;
  final bool refreshing;
  final String? reason;
  final List<LocalModelCandidate>? models;
  static const ttl = Duration(minutes: 1);
  static const _max = 9007199254740991;
  static const _name =
      r'^[A-Za-z0-9][A-Za-z0-9._-]*(?:/[A-Za-z0-9][A-Za-z0-9._-]*){0,2}:[A-Za-z0-9][A-Za-z0-9._-]*$';
  static const _reasons = {
    'not_observed',
    'expired',
    'clock_unavailable',
    'authority_changed',
    'invalid_catalogue_json',
    'invalid_catalogue',
    'redirect_refused',
    'http_status',
    'invalid_http_framing',
    'response_too_large',
    'transport_error',
    'deadline',
    'inventory_unavailable',
  };
  static Never _invalid() =>
      throw const FormatException('Invalid local model inventory');
  static bool _keys(Object? value, Set<String> keys) =>
      value is Map<String, dynamic> &&
      value.length == keys.length &&
      keys.every(value.containsKey);
  static bool _unknown(Object? value, Set<String> other) =>
      _keys(value, {'status', ...other}) &&
      (value as Map)['status'] == 'unknown' &&
      other.every((k) => value[k] == null);
  static bool _metadata(Map value) =>
      _unknown(value['account'], {'id', 'loginStatus'}) &&
      _unknown(value['billing'], {'currency', 'cost'}) &&
      _unknown(value['usage'], {'used', 'remaining', 'limit', 'resetAt'}) &&
      value['executionStatus'] == 'not_tested' &&
      value['authorizationStatus'] == 'not_assessed';
  static bool _time(Object? value) =>
      value == null || value is int && value > 0 && value < 8640000000000000;
  static bool _range(Object? value, int max) =>
      value is int && value >= 0 && value <= max;
  static bool _positiveOrNull(Object? value, int max) =>
      value == null || value is int && value > 0 && value <= max;
  static bool _exact(String pattern, Object? value) =>
      value is String && RegExp(pattern).stringMatch(value) == value;
  static LocalModelInventory parse(
    Map<String, dynamic> data,
    LocalInventoryScope scope,
  ) {
    if (!_keys(data, {'version', 'scope', 'inventory'}) ||
        data['version'] is! int ||
        data['version'] != 1 ||
        !_keys(data['scope'], {'runtimeId', 'instanceId', 'port', 'journalId'})) {
      _invalid();
    }
    final s = data['scope'] as Map;
    if (s['runtimeId'] != scope.runtimeId ||
        s['instanceId'] != scope.instanceId ||
        s['port'] is! int ||
        s['port'] != scope.port ||
        s['journalId'] != scope.journalId) {
      _invalid();
    }
    final value = data['inventory'];
    if (!_keys(value, {
      'source',
      'sourceProfile',
      'state',
      'observedAt',
      'lastAttemptAt',
      'refreshing',
      'reason',
      'models',
      'listedRowCount',
      'localCandidateCount',
      'excludedRowCount',
      'catalogueCoverage',
      'account',
      'billing',
      'usage',
      'modelLocality',
      'executionStatus',
      'authorizationStatus',
    })) {
      _invalid();
    }
    final v = value as Map<String, dynamic>;
    if (v['source'] != 'ollama_loopback_tags' ||
        v['sourceProfile'] != 'local-ollama' ||
        v['modelLocality'] != 'catalogue_evidence_only' ||
        !_metadata(v) ||
        !_time(v['observedAt']) ||
        !_time(v['lastAttemptAt']) ||
        v['refreshing'] is! bool ||
        (v['reason'] != null && !_reasons.contains(v['reason']))) {
      _invalid();
    }
    final state = switch (v['state']) {
      'unknown' => LocalInventoryState.unknown,
      'fresh' => LocalInventoryState.fresh,
      'stale' => LocalInventoryState.stale,
      _ => _invalid(),
    };
    final observed = v['observedAt'] as int?,
        attempt = v['lastAttemptAt'] as int?;
    final rows = v['models'];
    final listed = v['listedRowCount'],
        candidates = v['localCandidateCount'],
        excluded = v['excludedRowCount'];
    List<LocalModelCandidate>? parsed;
    if (state == LocalInventoryState.unknown) {
      if (observed != null ||
          rows != null ||
          listed != null ||
          candidates != null ||
          excluded != null ||
          v['catalogueCoverage'] != null ||
          v['reason'] == null ||
          v['reason'] == 'expired') {
        _invalid();
      }
    } else {
      if (observed == null ||
          (state == LocalInventoryState.fresh &&
              (attempt == null || attempt > observed)) ||
          rows is! List ||
          rows.length > 128 ||
          !_range(listed, 128) ||
          !_range(candidates, 128) ||
          !_range(excluded, 128) ||
          candidates != rows.length ||
          listed != (candidates as int) + (excluded as int) ||
          v['catalogueCoverage'] !=
              (excluded == 0
                  ? 'complete_listed_candidates'
                  : 'partial_unverified_rows') ||
          (state == LocalInventoryState.fresh
              ? v['reason'] != null
              : v['reason'] == null)) {
        _invalid();
      }
      parsed = [];
      String? previous;
      for (final raw in rows) {
        if (!_keys(raw, {
          'canonicalId',
          'modelDigest',
          'sizeBytes',
          'evidence',
          'reportedCapabilities',
          'reportedContextLength',
          'reportedEmbeddingLength',
          'reportedRunner',
          'executionStatus',
          'authorizationStatus',
          'account',
          'billing',
          'usage',
        })) {
          _invalid();
        }
        final row = raw as Map<String, dynamic>,
            name = row['canonicalId'],
            size = row['sizeBytes'],
            caps = row['reportedCapabilities'];
        if (!_exact(_name, name) ||
            utf8.encode(name as String).length > 256 ||
            RegExp(
              r'(?:^|[-_.:/])(?:cloud|remote)(?:$|[-_.:/])',
              caseSensitive: false,
            ).hasMatch(name) ||
            !_exact(r'^[0-9a-f]{64}$', row['modelDigest']) ||
            size is! int ||
            size <= 0 ||
            size > _max ||
            row['evidence'] != 'positive_size_gguf_catalogue_entry' ||
            !_metadata(row) ||
            !_positiveOrNull(row['reportedContextLength'], 2097152) ||
            !_positiveOrNull(row['reportedEmbeddingLength'], 65536) ||
            !(row['reportedRunner'] == null ||
                row['reportedRunner'] == 'ggml') ||
            (caps != null &&
                (caps is! List ||
                    caps.isEmpty ||
                    caps.length > 5 ||
                    caps.toSet().length != caps.length ||
                    caps.any(
                      (c) => !{
                        'completion',
                        'vision',
                        'tools',
                        'insert',
                        'thinking',
                      }.contains(c),
                    ))) ||
            (previous != null && previous.compareTo(name) >= 0)) {
          _invalid();
        }
        previous = name;
        parsed.add(LocalModelCandidate._(name, size));
      }
    }
    return LocalModelInventory._(
      state: state,
      observedAt: observed,
      lastAttemptAt: attempt,
      refreshing: v['refreshing'] as bool,
      reason: v['reason'] as String?,
      models: parsed == null ? null : List.unmodifiable(parsed),
      listed: listed as int?,
      excluded: excluded as int?,
    );
  }

  bool expiredAt(DateTime now) =>
      state == LocalInventoryState.stale ||
      observedAt != null &&
          (now.millisecondsSinceEpoch < observedAt! ||
              now.millisecondsSinceEpoch - observedAt! >= ttl.inMilliseconds);
}
