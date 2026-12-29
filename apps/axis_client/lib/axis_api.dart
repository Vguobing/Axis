import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

typedef Json = Map<String, dynamic>;

class AxisApiError implements Exception {
  final int status;
  final String code;
  final String message;
  const AxisApiError(this.status, this.code, this.message);
  @override
  String toString() => '$code ($status): $message';
}

String newDecisionId() {
  final random = Random.secure();
  return List.generate(
    24,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

class AxisApi {
  final Uri base;
  final HttpClient _client;
  String? _token;
  bool _managedProofRequired = false;
  String? _verifiedRuntimeId, _verifiedJournalId;
  String? get verifiedRuntimeId => _verifiedRuntimeId;
  String? get verifiedJournalId => _verifiedJournalId;
  AxisApi(String address, {HttpClient? client})
    : base = _validated(address),
      _client = client ?? HttpClient() {
    _client.connectionTimeout = const Duration(seconds: 5);
    _client.findProxy = (_) => 'DIRECT';
  }

  static Uri _validated(String address) {
    final uri = Uri.tryParse(address.trim());
    if (uri == null ||
        uri.scheme != 'http' ||
        uri.host != '127.0.0.1' ||
        uri.port < 1024 ||
        uri.port > 65535 ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.path.isNotEmpty && uri.path != '/')) {
      throw const FormatException('M1 accepts only http://127.0.0.1:port');
    }
    return Uri(scheme: 'http', host: '127.0.0.1', port: uri.port);
  }

  void setToken(String token) {
    if (token.trim().isEmpty) throw const FormatException('Token required');
    final normalized = token.trim();
    if (_managedProofRequired && _token != null && _token != normalized) {
      throw const FormatException(
        'Verified connection credential cannot be replaced',
      );
    }
    _token = normalized;
  }

  Future<Json> request(
    String method,
    String endpoint, {
    Json? data,
    bool auth = true,
  }) async {
    final uri = base.resolve(endpoint);
    if (uri.scheme != 'http' ||
        uri.host != base.host ||
        uri.port != base.port) {
      throw const FormatException('Invalid endpoint');
    }
    // Reverify the runtime identity before each managed admin request, not
    // merely on first login. A crashed host's port can be reused. Proof calls
    // themselves are unauthenticated and therefore do not recurse.
    final tokenAtStart = _token;
    if (auth && tokenAtStart != null && _managedProofRequired) {
      await verifyAdminHost(tokenAtStart, {
        'capabilities': [
          'host-proof-v1',
          if (_verifiedJournalId != null) 'journal-proof-v1',
        ],
      });
      if (_token != tokenAtStart) {
        throw const FormatException('Connection changed');
      }
    }
    final req = await _client
        .openUrl(method, uri)
        .timeout(const Duration(seconds: 5));
    req.followRedirects = false;
    if (auth && _token != null) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
      if (_verifiedJournalId != null) {
        req.headers.set('X-Axis-Journal-Id', _verifiedJournalId!);
      }
    }
    if (data != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(data));
    }
    final response = await req.close().timeout(const Duration(seconds: 7));
    final out = await utf8.decoder
        .bind(response)
        .join()
        .timeout(const Duration(seconds: 7));
    final decoded = jsonDecode(out);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid response');
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AxisApiError(
        response.statusCode,
        '${decoded['error'] ?? 'http_error'}',
        '${decoded['message'] ?? 'Request failed'}',
      );
    }
    return decoded;
  }

  // The supervisor API returns an identity proof before an administrator
  // credential is ever sent as a bearer. No health claim alone is trusted.
  Future<void> verifyAdminHost(String credential, Json health) async {
    if (!(health['capabilities'] as List? ?? []).contains('host-proof-v1')) {
      throw const AxisApiError(
        409,
        'unverified_host',
        'Current host cannot prove its identity; start the updated Axis host.',
      );
    }
    final token = credential.trim();
    if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(token)) {
      throw const AxisApiError(
        400,
        'invalid_token',
        'Local admin token has an invalid format.',
      );
    }
    final random = Random.secure();
    final nonce = List.generate(
      32,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final reply = await request(
      'GET',
      '/api/host/identity?challenge=$nonce',
      auth: false,
    );
    String sign(String value) =>
        Hmac(sha256, utf8.encode(token)).convert(utf8.encode(value)).toString();
    final expectedRuntime = sign('axis/runtime-identity/v1');
    final instance = reply['instanceId'];
    final proof = reply['proof'];
    bool sameHex(String expected, Object? candidate) {
      if (candidate is! String ||
          candidate.length != expected.length ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(candidate)) {
        return false;
      }
      var difference = 0;
      for (var i = 0; i < expected.length; i++) {
        difference |= expected.codeUnitAt(i) ^ candidate.codeUnitAt(i);
      }
      return difference == 0;
    }

    if (reply['runtimeId'] != expectedRuntime ||
        reply['nonce'] != nonce ||
        reply['port'] != base.port ||
        instance is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(instance) ||
        !sameHex(
          sign(
            [
              'axis/host-proof/v1',
              expectedRuntime,
              instance,
              base.port.toString(),
              nonce,
            ].join('\n'),
          ),
          proof,
        )) {
      throw const AxisApiError(
        403,
        'unverified_host',
        'Host identity could not be verified; credential was not sent.',
      );
    }
    if (_verifiedRuntimeId != null && _verifiedRuntimeId != expectedRuntime) {
      throw const AxisApiError(
        409,
        'journal_mismatch',
        'Verified runtime changed. No credential was sent.',
      );
    }
    final expectsJournal =
        _verifiedJournalId != null ||
        (health['capabilities'] as List? ?? []).contains('journal-proof-v1') ||
        reply.containsKey('journalId') ||
        reply.containsKey('journalProof');
    if (expectsJournal) {
      final journalId = reply['journalId'];
      if (journalId is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(journalId) ||
          !sameHex(
            sign(
              [
                'axis/journal-proof/v1',
                expectedRuntime,
                instance,
                base.port.toString(),
                nonce,
                journalId,
              ].join('\n'),
            ),
            reply['journalProof'],
          )) {
        throw const AxisApiError(
          403,
          'unverified_host',
          'Journal identity could not be verified; credential was not sent.',
        );
      }
      if (_verifiedJournalId != null && _verifiedJournalId != journalId) {
        throw const AxisApiError(
          409,
          'journal_mismatch',
          'The verified journal changed. No credential was sent.',
        );
      }
      _verifiedJournalId = journalId;
    }
    _verifiedRuntimeId = expectedRuntime;
    _managedProofRequired = true;
  }

  // A lookup is read-only even though POST keeps opaque intent fields out of
  // URLs. A missing result is not proof a delayed request will not commit.
  Future<Json?> _receipt(Json binding) async {
    final response = await request(
      'POST',
      '/api/recovery/lookup',
      data: binding,
    );
    switch (response['state']) {
      case 'committed':
        final result = response['result'];
        if (result is Json) return result;
        throw const FormatException('Invalid recovery receipt');
      case 'not_recorded':
        return null;
      case 'conflict':
        throw const AxisApiError(
          409,
          'recovery_conflict',
          'The stored request does not match this exact intent. Refresh; do not use a new key.',
        );
      default:
        throw const FormatException('Invalid recovery state');
    }
  }

  Future<Json?> workspaceReceipt(
    String kind,
    String target,
    String payload,
    String requestId,
  ) => workspaceReceiptDigest(
    kind,
    target,
    sha256.convert(utf8.encode(jsonEncode(payload))).toString(),
    requestId,
  );

  Future<Json?> workspaceReceiptDigest(
    String kind,
    String target,
    String digest,
    String requestId,
  ) => _receipt({
    'type': 'workspace',
    'kind': kind,
    'target': target,
    'digest': digest,
    'requestId': requestId,
  });

  Future<Json?> decisionReceipt(
    Json action,
    String choice,
    String decisionId,
  ) => _receipt({
    'type': 'decision',
    'decisionId': decisionId,
    'actionId': action['id'],
    'revision': action['revision'],
    'digest': action['digest'],
    'choice': choice,
  });

  Future<Json> health() => request('GET', '/api/health', auth: false);
  Future<Json> state() => request('GET', '/api/state');
  Future<Json> stateFor(String? sessionId) => sessionId == null
      ? state()
      : request(
          'GET',
          '/api/state?sessionId=${Uri.encodeQueryComponent(sessionId)}',
        );
  Future<Json> createProject(String name, String requestId) => request(
    'POST',
    '/api/projects',
    data: {'name': name, 'requestId': requestId},
  );
  Future<Json> createSession(
    String projectId,
    String title,
    String requestId,
  ) => request(
    'POST',
    '/api/projects/${Uri.encodeComponent(projectId)}/sessions',
    data: {'title': title, 'requestId': requestId},
  );
  Future<Json> sendMessage(String sessionId, String body, String requestId) =>
      request(
        'POST',
        '/api/sessions/${Uri.encodeComponent(sessionId)}/messages',
        data: {'body': body, 'requestId': requestId},
      );
  Future<Json> requestDemoApproval(String sessionId, String requestId) =>
      request(
        'POST',
        '/api/sessions/${Uri.encodeComponent(sessionId)}/demo-approval',
        data: {'requestId': requestId},
      );

  Future<Json> pair(String code, String name) async {
    final res = await request(
      'POST',
      '/api/pair',
      data: {'code': code.trim(), 'name': name.trim()},
      auth: false,
    );
    setToken(res['token'] as String);
    return res['device'] as Json;
  }

  Future<Json> createPairCode() => request('POST', '/api/pair-codes', data: {});
  Future<Json> createDemo() => request('POST', '/api/demo', data: {});
  Future<Json> devices() => request('GET', '/api/devices');
  Future<Json> revoke(String deviceId) =>
      request('POST', '/api/devices/$deviceId/revoke', data: {});
  Future<Json> decide(Json action, String choice, String decisionId) => request(
    'POST',
    '/api/actions/${action['id']}/decisions',
    data: {
      'revision': action['revision'],
      'digest': action['digest'],
      'choice': choice,
      'decisionId': decisionId,
    },
  );
  void close() {
    _token = null;
    _managedProofRequired = false;
    _verifiedRuntimeId = null;
    _verifiedJournalId = null;
    _client.close(force: true);
  }
}
