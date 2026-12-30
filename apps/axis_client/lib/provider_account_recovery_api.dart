// Standalone explicit recovery-v2 fixture client. No AxisApi, app, native
// channel, real provider/account or model integration. Only disposable token.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'provider_account_api.dart'
    show ProviderFixtureScope, decodeProviderFixtureJson;
import 'provider_account_recovery_outbox.dart';

const providerRecoveryCapability = 'provider-account-recovery-fixture-v2';
const _source = 'disposable_provider_account_recovery_fixture';
String _mac(String token, String text) =>
    Hmac(sha256, utf8.encode(token)).convert(utf8.encode(text)).toString();
bool _sameHex(Object? value, String expected) {
  if (!recoveryHex(value)) return false;
  final s = value as String;
  var delta = 0;
  for (var i = 0; i < 64; i++) {
    delta |= s.codeUnitAt(i) ^ expected.codeUnitAt(i);
  }
  return delta == 0;
}

bool _token(String t) {
  try {
    return recoveryMatch(t, RegExp(r'^[A-Za-z0-9_-]{43}$')) &&
        base64Url.encode(base64Url.decode('$t=')).replaceAll('=', '') == t;
  } catch (_) {
    return false;
  }
}

String _nonce() {
  final r = Random.secure();
  return List.generate(
    32,
    (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

RecoveryStableScope _stable(ProviderFixtureScope s) =>
    (runtimeId: s.runtimeId, journalId: s.journalId);
RecoveryJson _scopeJson(ProviderFixtureScope s) => {
  'runtimeId': s.runtimeId,
  'instanceId': s.instanceId,
  'port': s.port,
  'journalId': s.journalId,
};
bool _sameJson(RecoveryJson a, RecoveryJson b) =>
    a.length == b.length &&
    a.entries.every(
      (e) =>
          b.containsKey(e.key) &&
          b[e.key] == e.value &&
          b[e.key].runtimeType == e.value.runtimeType,
    );

final class ProviderRecoveryReceipt {
  final String kind, accountRef, state;
  final int credentialEpoch, createdAt;
  final String? attemptId, mode;
  final int? expiresAt, updatedAt;
  const ProviderRecoveryReceipt._({
    required this.kind,
    required this.accountRef,
    required this.state,
    required this.credentialEpoch,
    required this.createdAt,
    this.attemptId,
    this.mode,
    this.expiresAt,
    this.updatedAt,
  });
  factory ProviderRecoveryReceipt.parse(
    Object? value,
    ProviderRecoveryEntry entry, {
    required int now,
    int? committedAt,
  }) {
    final op = entry.operation, b = entry.binding;
    final attempt = [
      ProviderRecoveryOperation.addBegin,
      ProviderRecoveryOperation.reauthorizeBegin,
      ProviderRecoveryOperation.attemptCancel,
    ].contains(op);
    final p = recoveryExact(
      value,
      attempt
          ? [
              'kind',
              'attemptId',
              'accountRef',
              'credentialEpoch',
              'mode',
              'state',
              'createdAt',
              'expiresAt',
            ]
          : [
              'kind',
              'accountRef',
              'credentialEpoch',
              'state',
              'createdAt',
              'updatedAt',
            ],
    );
    if (p['kind'] != (attempt ? 'attempt' : 'account') ||
        !recoveryAccount(p['accountRef']) ||
        !recoveryEpoch(p['credentialEpoch']) ||
        !recoveryTime(p['createdAt']) ||
        p['createdAt'] > now + 5000 ||
        (b.containsKey('accountRef') && p['accountRef'] != b['accountRef'])) {
      recoveryInvalid();
    }
    if (attempt) {
      if (!recoveryUuid(p['attemptId']) ||
          !['add', 'reauthorize'].contains(p['mode']) ||
          !recoveryTime(p['expiresAt']) ||
          p['expiresAt'] - p['createdAt'] != 300000) {
        recoveryInvalid();
      }
      if (op == ProviderRecoveryOperation.addBegin &&
          (p['mode'] != 'add' ||
              p['state'] != 'pending' ||
              p['credentialEpoch'] != 1)) {
        recoveryInvalid();
      }
      if (op == ProviderRecoveryOperation.reauthorizeBegin &&
          (p['mode'] != 'reauthorize' ||
              p['state'] != 'pending' ||
              p['credentialEpoch'] != b['expectedEpoch'] + 1)) {
        recoveryInvalid();
      }
      if (op == ProviderRecoveryOperation.attemptCancel &&
          (p['state'] != 'cancelled' ||
              p['attemptId'] != b['attemptId'] ||
              p['credentialEpoch'] != b['expectedEpoch'])) {
        recoveryInvalid();
      }
      if (committedAt != null &&
          (op == ProviderRecoveryOperation.attemptCancel
              ? p['createdAt'] > committedAt
              : p['createdAt'] != committedAt)) {
        recoveryInvalid();
      }
    } else {
      final state = switch (op) {
        ProviderRecoveryOperation.bindingComplete => 'enabled',
        ProviderRecoveryOperation.disable => 'disabled',
        _ => 'revoked',
      };
      if (p['state'] != state ||
          p['credentialEpoch'] != b['expectedEpoch'] ||
          !recoveryTime(p['updatedAt']) ||
          p['updatedAt'] < p['createdAt'] ||
          p['updatedAt'] > now + 5000 ||
          (committedAt != null && p['updatedAt'] != committedAt)) {
        recoveryInvalid();
      }
    }
    return ProviderRecoveryReceipt._(
      kind: p['kind'],
      accountRef: p['accountRef'],
      state: p['state'],
      credentialEpoch: p['credentialEpoch'],
      createdAt: p['createdAt'],
      attemptId: p['attemptId'],
      mode: p['mode'],
      expiresAt: p['expiresAt'],
      updatedAt: p['updatedAt'],
    );
  }
}

final class ProviderRecoveryResult {
  final ProviderRecoveryDisposition disposition;
  final ProviderRecoveryReceipt? receipt;
  final int? terminalAt;
  bool get historical => disposition != ProviderRecoveryDisposition.unknown;
  const ProviderRecoveryResult._(
    this.disposition,
    this.receipt,
    this.terminalAt,
  );
  const ProviderRecoveryResult.unknown()
    : this._(ProviderRecoveryDisposition.unknown, null, null);
  factory ProviderRecoveryResult.parse(
    Object? raw,
    ProviderRecoveryEntry entry, {
    required int now,
  }) {
    if (raw is! RecoveryJson) recoveryInvalid();
    final state = raw['disposition'];
    if (state == 'unknown') {
      recoveryExact(raw, ['disposition']);
      return const ProviderRecoveryResult.unknown();
    }
    if (state == 'confirmed') {
      final p = recoveryExact(raw, [
            'disposition',
            'historical',
            'committedAt',
            'receipt',
          ]),
          at = p['committedAt'];
      if (p['historical'] != true ||
          !recoveryTime(at) ||
          at > now + 5000 ||
          (entry.operation == ProviderRecoveryOperation.bindingComplete &&
              at >= entry.binding['authorizationExpiresAt'])) {
        recoveryInvalid();
      }
      return ProviderRecoveryResult._(
        ProviderRecoveryDisposition.confirmed,
        ProviderRecoveryReceipt.parse(
          p['receipt'],
          entry,
          now: now,
          committedAt: at,
        ),
        at,
      );
    }
    if (state == 'rejected') {
      final p = recoveryExact(raw, [
            'disposition',
            'historical',
            'rejectedAt',
            'reason',
          ]),
          at = p['rejectedAt'];
      if (entry.operation == ProviderRecoveryOperation.bindingComplete ||
          p['historical'] != true ||
          p['reason'] != 'local_no_effect' ||
          !recoveryTime(at) ||
          at > now + 5000) {
        recoveryInvalid();
      }
      return ProviderRecoveryResult._(
        ProviderRecoveryDisposition.rejected,
        null,
        at,
      );
    }
    return recoveryInvalid();
  }
}

final class ProviderRecoveryAccount {
  final String accountRef, state, authorization;
  final int credentialEpoch, createdAt, updatedAt;
  const ProviderRecoveryAccount._(
    this.accountRef,
    this.state,
    this.authorization,
    this.credentialEpoch,
    this.createdAt,
    this.updatedAt,
  );
  factory ProviderRecoveryAccount.parse(Object? raw, {required int now}) {
    final p = recoveryExact(raw, [
      'accountRef',
      'provider',
      'state',
      'credentialEpoch',
      'createdAt',
      'updatedAt',
      'authorization',
      'providerIdentity',
      'plan',
    ]);
    if (!recoveryAccount(p['accountRef']) ||
        p['provider'] != 'deepseek' ||
        ![
          'enabled',
          'disabled',
          'reauthorizing',
          'revoked',
        ].contains(p['state']) ||
        !recoveryEpoch(p['credentialEpoch']) ||
        !recoveryTime(p['createdAt']) ||
        !recoveryTime(p['updatedAt']) ||
        p['createdAt'] > p['updatedAt'] ||
        p['updatedAt'] > now + 5000 ||
        !(p['state'] == 'enabled'
            ? [
                'configured_not_verified',
                'expired',
              ].contains(p['authorization'])
            : p['authorization'] == 'not_authorized') ||
        p['providerIdentity'] != 'unknown' ||
        p['plan'] != 'unknown') {
      recoveryInvalid();
    }
    return ProviderRecoveryAccount._(
      p['accountRef'],
      p['state'],
      p['authorization'],
      p['credentialEpoch'],
      p['createdAt'],
      p['updatedAt'],
    );
  }
}

enum ProviderRecoverySubmissionState {
  notSubmitted,
  unconfirmed,
  responseReceived,
}

final class ProviderRecoverySubmission {
  final ProviderRecoverySubmissionState state;
  final ProviderRecoveryReceipt? receipt;
  const ProviderRecoverySubmission._(this.state, [this.receipt]);
}

final class ProviderAccountRecoveryFixtureApi {
  final ProviderFixtureScope scope;
  final ProviderRecoveryOutboxStore outbox;
  final String _adminToken;
  final int Function() _clock;
  bool _closed = false, _busy = false, _clockFault = false;
  int _generation = 0, _last = -1;
  HttpClient? _client;
  ProviderAccountRecoveryFixtureApi({
    required this.scope,
    required String fixtureAdminToken,
    required this.outbox,
    int Function()? clock,
  }) : _adminToken = fixtureAdminToken,
       _clock = clock ?? _wall {
    if (!recoveryScopeValid(_stable(scope)) ||
        !recoveryHex(scope.instanceId) ||
        scope.port < 1024 ||
        scope.port > 65535 ||
        !_token(_adminToken) ||
        _mac(_adminToken, 'axis/runtime-identity/v1') != scope.runtimeId) {
      recoveryInvalid();
    }
  }
  static int _wall() => DateTime.now().millisecondsSinceEpoch;
  int _now() {
    int t;
    try {
      t = _clock();
    } catch (_) {
      _clockFault = true;
      recoveryInvalid();
    }
    if (_clockFault || !recoveryTime(t) || t < _last) {
      _clockFault = true;
      recoveryInvalid();
    }
    _last = t;
    return t;
  }

  void cancelRequests() {
    _generation++;
    _client?.close(force: true);
  }

  void close() {
    _closed = true;
    cancelRequests();
  }

  bool _active(bool Function() f) {
    try {
      return f();
    } catch (_) {
      return false;
    }
  }

  Future<List<ProviderRecoveryEntry>> pending() async {
    final list = await outbox.pending();
    if (list.length > 128 ||
        list.map((e) => e.intentId).toSet().length != list.length) {
      recoveryInvalid();
    }
    return List.unmodifiable(list.where((e) => e.scope == _stable(scope)));
  }

  /// Always persist BEFORE opening a possible mutation request. A successful
  /// POST still leaves an exact pending entry; only explicit lookup terminal
  /// proof may terminalize it, never status/absence/error.
  Future<ProviderRecoverySubmission> submit(
    ProviderRecoveryEntry entry, {
    required bool Function() scopeCurrent,
    required bool confirmed,
  }) async {
    if (_closed ||
        _busy ||
        !confirmed ||
        entry.scope != _stable(scope) ||
        !_active(scopeCurrent)) {
      return const ProviderRecoverySubmission._(
        ProviderRecoverySubmissionState.notSubmitted,
      );
    }
    _busy = true;
    final gen = _generation;
    bool recorded = false;
    bool current() => !_closed && gen == _generation && _active(scopeCurrent);
    try {
      // Durable store denies duplicates and any unresolved conflicting intent.
      await outbox.put(entry);
      recorded = true;
      if (!current()) recoveryInvalid();
      if (entry.operation == ProviderRecoveryOperation.bindingComplete &&
          entry.binding['authorizationExpiresAt'] <= _now()) {
        recoveryInvalid();
      }
      final value = await _request(
        entry.operation.action,
        entry.mutationParams,
        current,
        entry: entry,
      );
      if (!current()) recoveryInvalid();
      final now = _now();
      final attempt = [
        ProviderRecoveryOperation.addBegin,
        ProviderRecoveryOperation.reauthorizeBegin,
        ProviderRecoveryOperation.attemptCancel,
      ].contains(entry.operation);
      RecoveryJson receipt;
      if (attempt) {
        final v = recoveryExact(value, [
          'attemptId',
          'accountRef',
          'provider',
          'mode',
          'credentialEpoch',
          'state',
          'createdAt',
          'expiresAt',
        ]);
        if (v['provider'] != 'deepseek') recoveryInvalid();
        receipt = {
          'kind': 'attempt',
          for (final k in [
            'attemptId',
            'accountRef',
            'credentialEpoch',
            'mode',
            'state',
            'createdAt',
            'expiresAt',
          ])
            k: v[k],
        };
      } else {
        final a = ProviderRecoveryAccount.parse(value, now: now);
        if (entry.operation == ProviderRecoveryOperation.bindingComplete &&
            a.authorization != 'configured_not_verified') {
          recoveryInvalid();
        }
        receipt = {
          'kind': 'account',
          'accountRef': a.accountRef,
          'credentialEpoch': a.credentialEpoch,
          'state': a.state,
          'createdAt': a.createdAt,
          'updatedAt': a.updatedAt,
        };
      }
      return ProviderRecoverySubmission._(
        ProviderRecoverySubmissionState.responseReceived,
        ProviderRecoveryReceipt.parse(receipt, entry, now: now),
      );
    } catch (_) {
      // If put acknowledgment itself was lost, no POST was attempted, but a
      // persisted pending row may exist. A future put/restore fails closed.
      return ProviderRecoverySubmission._(
        recorded
            ? ProviderRecoverySubmissionState.unconfirmed
            : ProviderRecoverySubmissionState.notSubmitted,
      );
    } finally {
      _busy = false;
    }
  }

  /// Explicit lookup only, including after restart and fresh instance proof.
  /// No auto dispatch, no creation of missing entries, no status inference.
  Future<ProviderRecoveryResult> recover(
    ProviderRecoveryEntry entry, {
    required bool Function() scopeCurrent,
  }) async {
    if (_closed ||
        _busy ||
        entry.scope != _stable(scope) ||
        !_active(scopeCurrent)) {
      return const ProviderRecoveryResult.unknown();
    }
    _busy = true;
    final gen = _generation;
    bool current() => !_closed && gen == _generation && _active(scopeCurrent);
    try {
      final entries = await pending();
      if (!current() || !entries.any((e) => e.encode() == entry.encode())) {
        return const ProviderRecoveryResult.unknown();
      }
      final raw = await _request('lookup', entry.lookupParams, current);
      if (!current()) recoveryInvalid();
      final proof = ProviderRecoveryResult.parse(raw, entry, now: _now());
      if (proof.disposition != ProviderRecoveryDisposition.unknown) {
        if (!current()) recoveryInvalid();
        await outbox.terminalize(entry, proof.disposition);
        if (!current()) recoveryInvalid();
      }
      return proof;
    } catch (_) {
      return const ProviderRecoveryResult.unknown();
    } finally {
      _busy = false;
    }
  }

  Future<List<ProviderRecoveryAccount>> status({
    required bool Function() scopeCurrent,
  }) async {
    if (_closed || _busy || !_active(scopeCurrent)) recoveryInvalid();
    _busy = true;
    final gen = _generation;
    bool current() => !_closed && gen == _generation && _active(scopeCurrent);
    try {
      final raw = recoveryExact(
            await _request('status', {'actorId': 'host-admin'}, current),
            ['accounts'],
          ),
          rows = raw['accounts'];
      if (!current() || rows is! List || rows.length > 128) recoveryInvalid();
      final now = _now(),
          result = List<ProviderRecoveryAccount>.unmodifiable(
            rows.map((r) => ProviderRecoveryAccount.parse(r, now: now)),
          );
      if (result.map((a) => a.accountRef).toSet().length != result.length) {
        recoveryInvalid();
      }
      return result;
    } finally {
      _busy = false;
    }
  }

  Uri _uri(String path) => Uri.parse('http://127.0.0.1:${scope.port}$path');
  Future<Object?> _request(
    String action,
    RecoveryJson params,
    bool Function() current, {
    ProviderRecoveryEntry? entry,
  }) async {
    if (!current()) recoveryInvalid();
    final client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
    client.autoUncompress = false;
    client.connectionTimeout = const Duration(seconds: 5);
    client.maxConnectionsPerHost = 1;
    var connected = false;
    client.connectionFactory = (uri, proxyHost, proxyPort) {
      if (connected ||
          !current() ||
          uri.scheme != 'http' ||
          uri.host != '127.0.0.1' ||
          uri.port != scope.port ||
          proxyHost != null ||
          proxyPort != null) {
        throw const SocketException('Recovery fixture reconnect denied');
      }
      connected = true;
      return Socket.startConnect(InternetAddress.loopbackIPv4, scope.port);
    };
    _client = client;
    Future<RecoveryJson> public(String path) async {
      if (!current()) recoveryInvalid();
      final req = await client
          .getUrl(_uri(path))
          .timeout(const Duration(seconds: 5));
      if (!current()) {
        req.abort();
        recoveryInvalid();
      }
      req.followRedirects = false;
      final response = await req.close().timeout(const Duration(seconds: 5));
      if (!current() ||
          response.statusCode != 200 ||
          !response.persistentConnection) {
        recoveryInvalid();
      }
      return _read(response, 8192);
    }

    try {
      final h = recoveryExact(await public('/api/health'), [
            'ok',
            'protocol',
            'mode',
            'host',
            'capabilities',
          ]),
          caps = h['capabilities'];
      if (!current() ||
          h['ok'] != true ||
          h['protocol'] is! int ||
          h['protocol'] != 1 ||
          h['mode'] != 'local-demo-marker' ||
          h['host'] != '127.0.0.1' ||
          caps is! List ||
          caps.length > 32 ||
          caps.any((x) => x is! String) ||
          caps.toSet().length != caps.length ||
          !caps.contains(providerRecoveryCapability) ||
          caps.contains('provider-account-fixture-v1') ||
          !caps.contains('host-proof-v1') ||
          !caps.contains('journal-proof-v1')) {
        recoveryInvalid();
      }
      final nonce = _nonce(),
          proof = recoveryExact(
            await public('/api/host/identity?challenge=$nonce'),
            [
              'runtimeId',
              'instanceId',
              'port',
              'nonce',
              'proof',
              'journalId',
              'journalProof',
            ],
          );
      final parts = [
        scope.runtimeId,
        scope.instanceId,
        scope.port.toString(),
        nonce,
      ];
      if (!current() ||
          proof['runtimeId'] != scope.runtimeId ||
          proof['instanceId'] != scope.instanceId ||
          proof['port'] is! int ||
          proof['port'] != scope.port ||
          proof['journalId'] != scope.journalId ||
          proof['nonce'] != nonce ||
          !_sameHex(
            proof['proof'],
            _mac(_adminToken, ['axis/host-proof/v1', ...parts].join('\n')),
          ) ||
          !_sameHex(
            proof['journalProof'],
            _mac(
              _adminToken,
              ['axis/journal-proof/v1', ...parts, scope.journalId].join('\n'),
            ),
          )) {
        recoveryInvalid();
      }
      final at = _now(), requestNonce = _nonce();
      if (entry?.operation == ProviderRecoveryOperation.bindingComplete &&
          entry!.binding['authorizationExpiresAt'] <= at) {
        recoveryInvalid();
      }
      final List<dynamic> body;
      if (action == 'lookup') {
        final op = ProviderRecoveryOperation.parse(params['operation']),
            b = recoveryExact(params['binding'], op.fields);
        body = [
          params['actorId'],
          op.wire,
          op.fields.map((k) => b[k]).toList(),
        ];
      } else {
        body = params.values.toList();
      }
      final payload = {
        ..._scopeJson(scope),
        'nonce': requestNonce,
        'issuedAt': at,
        'action': action,
        'params': params,
        'proof': _mac(
          _adminToken,
          jsonEncode([
            'axis/provider-account-recovery-control/v2',
            scope.runtimeId,
            scope.instanceId,
            scope.port,
            scope.journalId,
            requestNonce,
            at,
            action,
            body,
          ]),
        ),
      };
      final bytes = utf8.encode(jsonEncode(payload));
      final req = await client
          .postUrl(_uri('/api/host/provider-account-recovery-v2/$action'))
          .timeout(const Duration(seconds: 5));
      if (!current() ||
          (entry?.operation == ProviderRecoveryOperation.bindingComplete &&
              entry!.binding['authorizationExpiresAt'] <= _now())) {
        req.abort();
        recoveryInvalid();
      }
      req.followRedirects = false;
      req.persistentConnection = false;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_adminToken');
      req.headers.set('X-Axis-Journal-Id', scope.journalId);
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      req.contentLength = bytes.length;
      req.add(bytes);
      final response = await req.close().timeout(const Duration(seconds: 20));
      if (!current() || response.statusCode != 200) recoveryInvalid();
      final r = recoveryExact(await _read(response, 512 * 1024), [
        'version',
        'source',
        'synthetic',
        'scope',
        'value',
      ]);
      if (!current() ||
          r['version'] is! int ||
          r['version'] != 2 ||
          r['source'] != _source ||
          r['synthetic'] != true ||
          !_sameJson(
            recoveryExact(r['scope'], _scopeJson(scope).keys.toList()),
            _scopeJson(scope),
          )) {
        recoveryInvalid();
      }
      return r['value'];
    } finally {
      client.close(force: true);
      if (identical(_client, client)) _client = null;
    }
  }

  static Future<RecoveryJson> _read(HttpClientResponse r, int max) async {
    if (r.headers.contentType?.mimeType != 'application/json' ||
        r.headers.value('content-encoding') != null ||
        r.headers.value('cache-control') != 'no-store' ||
        r.contentLength > max) {
      recoveryInvalid();
    }
    final bytes = await r
        .fold<List<int>>([], (a, b) {
          if (a.length + b.length > max) recoveryInvalid();
          return a..addAll(b);
        })
        .timeout(const Duration(seconds: 5));
    return decodeProviderFixtureJson(bytes, maxBytes: max);
  }
}
