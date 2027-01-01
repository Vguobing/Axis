import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'remote_contract.dart';
import 'local_workbench_candidate.dart';
import 'local_model_inventory.dart';
import 'native_model_qa.dart';
import 'remote_admin_v2.dart';
import 'remote_device_list_v2.dart';

typedef Json = Map<String, dynamic>;

class AxisApiError implements Exception {
  final int status;
  final String code;
  final String message;
  const AxisApiError(this.status, this.code, this.message);
  @override
  String toString() => '$code ($status): $message';
}

// A page is a strict, bounded read of one exact session; it is never a
// replacement for the authoritative current workbench snapshot.
final class AxisHistoryPage {
  AxisHistoryPage._(
    this.sessionId,
    this.messages,
    this.hasMore,
    this.nextBeforeSeq,
  );

  final String sessionId;
  final List<Json> messages;
  final bool hasMore;
  final int? nextBeforeSeq;
  static const maxSeq = 9007199254740991;
  static final _id = RegExp(r'^[a-zA-Z0-9-]{1,128}$');
  static bool validId(Object? value) =>
      value is String &&
      _id.hasMatch(value) &&
      _id.firstMatch(value)?.group(0) == value;
  static bool validSeq(Object? value) =>
      value is int && value > 0 && value <= maxSeq;
  static bool _keys(Json value, Set<String> keys) =>
      value.length == keys.length && keys.every(value.containsKey);

  // Also used for the initial snapshot before history is enabled.
  static List<Json> validateMessages(
    Object? value,
    String sessionId,
    int limit, {
    int? beforeSeq,
  }) {
    if (!validId(sessionId) || value is! List || value.length > limit) {
      throw const FormatException('Invalid history messages');
    }
    final result = <Json>[];
    final ids = <String>{};
    int prev = 0;
    for (final entry in value) {
      if (entry is! Json ||
          !_keys(entry, {
            'seq',
            'id',
            'sessionId',
            'role',
            'body',
            'createdAt',
            'actionId',
          }) ||
          entry['sessionId'] != sessionId ||
          !validSeq(entry['seq']) ||
          !validId(entry['id']) ||
          !ids.add(entry['id'] as String) ||
          !['user', 'assistant', 'system'].contains(entry['role']) ||
          entry['body'] is! String ||
          (entry['body'] as String).length > 2000 ||
          entry['createdAt'] is! int ||
          (entry['createdAt'] as int) < 0 ||
          (entry['createdAt'] as int) > 8640000000000000 ||
          (entry['actionId'] != null && !validId(entry['actionId']))) {
        throw const FormatException('Invalid history message');
      }
      final seq = entry['seq'] as int;
      if (seq <= prev || (beforeSeq != null && seq >= beforeSeq)) {
        throw const FormatException('Invalid history ordering');
      }
      prev = seq;
      result.add(Map.unmodifiable(entry));
    }
    return List.unmodifiable(result);
  }

  static AxisHistoryPage parse(
    Json data,
    String sessionId,
    int beforeSeq,
    int limit,
  ) {
    if (!validId(sessionId) ||
        !validSeq(beforeSeq) ||
        limit < 1 ||
        limit > 50 ||
        !_keys(data, {'sessionId', 'messages', 'hasMore', 'nextBeforeSeq'}) ||
        data['sessionId'] != sessionId ||
        data['hasMore'] is! bool) {
      throw const FormatException('Invalid history page');
    }
    final messages = validateMessages(
      data['messages'],
      sessionId,
      limit,
      beforeSeq: beforeSeq,
    );
    final more = data['hasMore'] as bool;
    final cursor = data['nextBeforeSeq'];
    if (more
        ? messages.length != limit ||
              !validSeq(cursor) ||
              cursor != messages.first['seq']
        : cursor != null) {
      throw const FormatException('Invalid history cursor');
    }
    return AxisHistoryPage._(sessionId, messages, more, cursor as int?);
  }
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
  String? _verifiedRuntimeId, _verifiedJournalId, _verifiedInstanceId;
  String? _remoteCapabilityInstance;
  String? _candidateInstance;
  bool get localCandidateAvailable =>
      _candidateInstance != null &&
      _candidateInstance == _verifiedInstanceId &&
      _verifiedJournalId != null;
  String? _inventoryCapabilityInstance;
  String? _nativeQACapabilityInstance;
  HttpClient? _nativeQAClient;
  int _nativeQAGeneration = 0;
  bool _nativeQABusy = false;
  HttpClient? _inventoryClient;
  int _inventoryGeneration = 0;
  bool _inventoryBusy = false;
  bool? _remoteControlAdvertised;
  HttpClient? _remoteControlClient;
  bool _remoteBusy = false;
  String? get verifiedRuntimeId => _verifiedRuntimeId;
  String? get verifiedJournalId => _verifiedJournalId;
  // Presentation admission only. Native PowerBox still supplies the actual
  // folder authority; this tuple merely binds the current local UI context.
  ({String runtimeId, String instanceId, String journalId, int port})?
  get localProjectPreviewIdentity {
    final runtime = _verifiedRuntimeId,
        instance = _verifiedInstanceId,
        journal = _verifiedJournalId;
    if (!_managedProofRequired ||
        _token == null ||
        base.scheme != 'http' ||
        base.host != '127.0.0.1' ||
        runtime == null ||
        instance == null ||
        journal == null) {
      return null;
    }
    return (
      runtimeId: runtime,
      instanceId: instance,
      journalId: journal,
      port: base.port,
    );
  }

  final bool renewalFixtureEnabled;
  AxisApi(
    String address, {
    HttpClient? client,
    this.renewalFixtureEnabled = false,
  }) : base = _validated(address),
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
    int? maxResponseBytes,
    bool requireCandidate = false,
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
      await _verifyAdminHost(tokenAtStart, {
        'capabilities': [
          'host-proof-v1',
          if (_verifiedJournalId != null) 'journal-proof-v1',
        ],
      });
      if (_token != tokenAtStart) {
        throw const FormatException('Connection changed');
      }
    }
    if (requireCandidate &&
        (!localCandidateAvailable ||
            _token == null ||
            !_managedProofRequired ||
            !auth)) {
      throw const FormatException('Candidate capability lost');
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
      if (requireCandidate) {
        final bytes = utf8.encode(jsonEncode(data));
        req.contentLength = bytes.length;
        req.add(bytes);
      } else {
        req.write(jsonEncode(data));
      }
    }
    final response = await req.close().timeout(const Duration(seconds: 7));
    final String out;
    if (maxResponseBytes == null) {
      out = await utf8.decoder
          .bind(response)
          .join()
          .timeout(const Duration(seconds: 7));
    } else {
      final bytes = await response
          .fold<List<int>>(<int>[], (buffer, chunk) {
            if (buffer.length + chunk.length > maxResponseBytes) {
              throw const FormatException('Response too large');
            }
            return buffer..addAll(chunk);
          })
          .timeout(const Duration(seconds: 7));
      out = utf8.decode(bytes);
    }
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
    if (requireCandidate &&
        method == 'POST' &&
        endpoint.endsWith('/messages') &&
        ((decoded['state'] == 'pending' && response.statusCode != 202) ||
            (decoded['state'] == 'committed' && response.statusCode != 200))) {
      throw const FormatException('Candidate response status mismatch');
    }
    return decoded;
  }

  // The supervisor API returns an identity proof before an administrator
  // credential is ever sent as a bearer. No health claim alone is trusted.
  Future<void> verifyAdminHost(String credential, Json health) async {
    final verified = await _verifyAdminHost(credential, health);
    // Only the explicit connection path receives actual health. Internal
    // re-proofs use a synthetic capability list for compatibility; they must
    // neither invent support nor erase it on the same verified instance.
    if (_verifiedRuntimeId == verified.runtime &&
        _verifiedInstanceId == verified.instance &&
        _verifiedJournalId == verified.journal) {
      _candidateInstance =
          health['mode'] == candidateHealthMode &&
              (health['capabilities'] as List? ?? []).contains(
                candidateCapability,
              ) &&
              (health['capabilities'] as List? ?? []).contains(
                'journal-proof-v1',
              ) &&
              verified.journal != null
          ? verified.instance
          : null;
      _remoteCapabilityInstance = verified.instance;
      _remoteControlAdvertised = (health['capabilities'] as List? ?? [])
          .contains('remote-control-v1');
      _inventoryCapabilityInstance =
          (health['capabilities'] as List? ?? []).contains(
            'local-model-inventory-v1',
          )
          ? verified.instance
          : null;
      _nativeQACapabilityInstance =
          (health['capabilities'] as List? ?? []).contains('native-model-qa-v1')
          ? verified.instance
          : null;
    }
  }

  Future<_ManagedIdentity> _verifyAdminHost(
    String credential,
    Json health, {
    HttpClient? proofClient,
  }) async {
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
    final reply = proofClient == null
        ? await request(
            'GET',
            '/api/host/identity?challenge=$nonce',
            auth: false,
          )
        : await _remoteV2PublicJson(
            proofClient,
            base.resolve('/api/host/identity?challenge=$nonce'),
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
    if (_verifiedInstanceId != instance) {
      // A new instance can be an older helper or have different capabilities.
      // Reproof authenticates it but does not silently confer feature support.
      _candidateInstance = null;
      _remoteCapabilityInstance = null;
      _remoteControlAdvertised = null;
      _inventoryCapabilityInstance = null;
      cancelLocalModelInventory();
      _nativeQACapabilityInstance = null;
      cancelNativeQARequests();
    }
    _verifiedRuntimeId = expectedRuntime;
    _verifiedInstanceId = instance;
    _managedProofRequired = true;
    return _ManagedIdentity(
      expectedRuntime,
      instance,
      base.port,
      _verifiedJournalId,
    );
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
  Future<AxisHistoryPage> history(
    String sessionId,
    int beforeSeq,
    int limit,
  ) async {
    if (!AxisHistoryPage.validId(sessionId) ||
        !AxisHistoryPage.validSeq(beforeSeq) ||
        limit < 1 ||
        limit > 50 ||
        _token == null) {
      throw const FormatException('Invalid history request');
    }
    // Real local transport only. No redirect, proof/journal behavior is the
    // same as other local authenticated reads. At most 1 MiB decoded JSON.
    final data = await request(
      'GET',
      '/api/sessions/$sessionId/history?beforeSeq=$beforeSeq&limit=$limit',
      maxResponseBytes: 1024 * 1024,
    );
    return AxisHistoryPage.parse(data, sessionId, beforeSeq, limit);
  }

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
  Future<Json> candidateState(String? session) => request(
    'GET',
    session == null
        ? '/api/state'
        : '/api/state?sessionId=${Uri.encodeQueryComponent(session)}',
    requireCandidate: true,
    maxResponseBytes: 1024 * 1024,
  );
  Future<CandidateReceipt> candidateSubmit(
    String session,
    String body,
    String key,
  ) async {
    if (!candidatePromptValid(body)) {
      throw const FormatException('Invalid candidate prompt');
    }
    final reply = await request(
      'POST',
      '/api/sessions/${Uri.encodeComponent(session)}/messages',
      data: {'body': body, 'requestId': key},
      requireCandidate: true,
      maxResponseBytes: 16384,
    );
    return CandidateReceipt.parse(reply, session, key, submitted: true);
  }

  Future<CandidateReceipt> candidateLookup(
    String session,
    String key,
    String digest,
  ) async {
    final reply = await request(
      'POST',
      '/api/recovery/lookup',
      data: {
        'type': 'workspace',
        'kind': 'message',
        'target': session,
        'requestId': key,
        'digest': digest,
      },
      requireCandidate: true,
      maxResponseBytes: 16384,
    );
    return CandidateReceipt.parse(reply, session, key);
  }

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

  /// Eligible for local verified administration; this is not a claim that a
  /// listener is open or that an older host actually supports remote control.
  bool get remoteAvailable =>
      _managedProofRequired &&
      _remoteSecret(_token) &&
      _remoteHex(_verifiedRuntimeId) &&
      _remoteHex(_verifiedInstanceId) &&
      _remoteHex(_verifiedJournalId) &&
      _remoteSign(_token!, 'axis/runtime-identity/v1') == _verifiedRuntimeId;

  /// Confirmed support as advertised by actual health for the currently
  /// verified instance. Eligibility alone does not imply an old host has it.
  bool get remoteControlSupported =>
      remoteAvailable &&
      _remoteCapabilityInstance == _verifiedInstanceId &&
      _remoteControlAdvertised == true;

  Future<Json> remoteStatus() => _remoteAction(
    'status',
    {},
    [],
    (reply, identity) => _remoteStatusReply(reply, identity),
  );

  Future<List<Json>> remoteInterfaces() => _remoteAction('interfaces', {}, [], (
    reply,
    identity,
  ) {
    if (!_remoteKeys(reply, {'interfaces'}) || reply['interfaces'] is! List) {
      _remoteInvalidReply();
    }
    final list = reply['interfaces'] as List;
    if (list.length > 128) _remoteInvalidReply();
    final seen = <String>{};
    final result = <Json>[];
    for (final item in list) {
      if (item is! Json ||
          !_remoteKeys(item, {'interfaceName', 'address'}) ||
          !_remoteInterface(item['interfaceName']) ||
          !_remoteAddress(item['address']) ||
          !seen.add(item['address'] as String)) {
        _remoteInvalidReply();
      }
      result.add(Json.unmodifiable(item));
    }
    return List.unmodifiable(result);
  });

  Future<Json> remoteStart({
    required String interfaceName,
    required String address,
    required int port,
    required bool confirm,
  }) {
    if (!confirm ||
        !_remoteInterface(interfaceName) ||
        !_remoteAddress(address) ||
        !_remotePort(port)) {
      _remoteInvalidInput();
    }
    return _remoteAction(
      'start',
      {
        'interfaceName': interfaceName,
        'address': address,
        'port': port,
        'confirm': true,
      },
      [interfaceName, address, port, true],
      (reply, identity) {
        final status = _remoteStatusReply(reply, identity);
        if (status['state'] != 'active' ||
            status['interfaceName'] != interfaceName ||
            status['address'] != address ||
            status['port'] != port) {
          _remoteInvalidReply();
        }
        return status;
      },
    );
  }

  Future<Json> remoteStop({required bool confirm}) {
    if (!confirm) _remoteInvalidInput();
    return _remoteAction('stop', {'confirm': true}, [true], (reply, identity) {
      final status = _remoteStatusReply(reply, identity);
      if (status['state'] != 'closed') _remoteInvalidReply();
      return status;
    });
  }

  Future<Json> remoteInvite({required bool confirm}) {
    if (!confirm) _remoteInvalidInput();
    return _remoteAction('invite', {'confirm': true}, [true], (
      reply,
      identity,
    ) {
      if (!_remoteKeys(reply, {'invitation'}) || reply['invitation'] is! Json) {
        _remoteInvalidReply();
      }
      final RemoteInvitation invitation;
      try {
        invitation = RemoteInvitation.fromJson(reply['invitation'] as Json);
      } catch (_) {
        _remoteInvalidReply();
      }
      if (invitation.scope.runtimeId != identity.runtime ||
          invitation.scope.journalId != identity.journal ||
          !invitation.isLiveAt(DateTime.now().millisecondsSinceEpoch)) {
        _remoteInvalidReply();
      }
      return Json.unmodifiable(invitation.toJson());
    });
  }

  Future<Json> remoteRevoke({required String deviceId, required bool confirm}) {
    if (!confirm || !isRemoteActorId(deviceId)) _remoteInvalidInput();
    return _remoteAction(
      'revoke',
      {'deviceId': deviceId, 'confirm': true},
      [deviceId, true],
      (reply, identity) {
        if (!_remoteKeys(reply, {'device'})) _remoteInvalidReply();
        final device = _remoteDevice(reply['device'], remoteOnly: true);
        if (device['id'] != deviceId || device['revokedAt'] == null) {
          _remoteInvalidReply();
        }
        return device;
      },
    );
  }

  Future<List<Json>> remoteDevices() => _remoteReadDevices((reply, identity) {
    if (!_remoteKeys(reply, {'devices'}) || reply['devices'] is! List) {
      _remoteInvalidReply();
    }
    final result = <Json>[], seen = <String>{};
    for (final item in reply['devices'] as List) {
      final device = _remoteDevice(item, remoteOnly: false);
      final id = device['id'] as String;
      if (!seen.add(id)) _remoteInvalidReply();
      if (isRemoteActorId(id)) result.add(device);
    }
    return List.unmodifiable(result);
  });

  /// Explicit opt-in read model only. Never falls back to the V1 parser,
  /// prepares a migration, starts a listener, or changes enrollment.
  /// Requires actual V2 list capability and a fresh verified host identity
  /// on every call, regardless of cached V1 capability.
  Future<RemoteDeviceAuthorizationListV2> remoteDeviceAuthorizationsV2() =>
      _remoteCall<RemoteDeviceAuthorizationListV2>(
        'POST',
        '/api/host/remote/devices-v2',
        v2Consent: RemoteAdminV2Consent.readDevices(),
      );

  /// Explicit injected test lane; a production AxisApi cannot use it even if
  /// a host advertises the fixture capability. Every action re-proves identity.
  Future<T> remoteRenewalFixture<T>(RemoteAdminV2Consent consent) {
    if (!renewalFixtureEnabled || !consent.renewalFixture) {
      throw const AxisApiError(
        403,
        'remote_unverified',
        'Renewal fixture unavailable.',
      );
    }
    return _remoteCall<T>(
      'POST',
      '/api/host/remote/${consent.action}',
      v2Consent: consent,
    );
  }

  Future<T> _remoteAction<T>(
    String action,
    Json params,
    List<Object> binding,
    T Function(Json, _ManagedIdentity) parse,
  ) => _remoteCall(
    'POST',
    '/api/host/remote/$action',
    action: action,
    params: params,
    binding: binding,
    parse: parse,
  );
  Future<T> _remoteReadDevices<T>(T Function(Json, _ManagedIdentity) parse) =>
      _remoteCall('GET', '/api/devices', parse: parse);

  // Fresh authenticated identity and immutable intent, one direct loopback
  // request. Generic AxisApi.request would re-verify *after* signing the
  // envelope and risk mixing two instances. This path never uses that flow.
  Future<T> _remoteCall<T>(
    String method,
    String path, {
    String? action,
    Json? params,
    List<Object>? binding,
    T Function(Json, _ManagedIdentity)? parse,
    RemoteAdminV2Consent? v2Consent,
  }) async {
    if (!remoteAvailable) {
      throw const AxisApiError(
        403,
        'remote_unverified',
        'Verify the local administrator connection first.',
      );
    }
    if (_remoteCapabilityInstance != _verifiedInstanceId ||
        _remoteControlAdvertised == null) {
      throw const AxisApiError(
        409,
        'remote_instance_changed',
        'Reconnect to the local Axis host before managing phone devices.',
      );
    }
    if (!remoteControlSupported) {
      throw const AxisApiError(
        404,
        'remote_unsupported',
        'Update and reconnect the local Axis host to manage phone devices.',
      );
    }
    if (_remoteBusy) {
      throw const AxisApiError(
        409,
        'remote_busy',
        'Another remote administration request is pending.',
      );
    }
    final token = _token!,
        initial = _ManagedIdentity(
          _verifiedRuntimeId!,
          _verifiedInstanceId!,
          base.port,
          _verifiedJournalId,
        );
    _remoteBusy = true;
    bool dispatched = false;
    HttpClient? direct;
    try {
      // The V2 list deliberately takes the same exclusive busy/client
      // slot as V1 admin actions. Fetch its actual capabilities and proof
      // directly, anonymously and bounded; never accept cached/synthetic
      // capability claims or re-use the V1 action grammar.
      final _ManagedIdentity fresh;
      RemoteAdminV2Request? v2Request;
      if (v2Consent != null) {
        direct = _newRemoteDirectClient();
        _remoteControlClient = direct;
        final attempt = RemoteAdminV2Attempt(
          identity: RemoteAdminV2Identity(
            runtimeId: initial.runtime,
            instanceId: initial.instance,
            journalId: initial.journal!,
            port: initial.port,
          ),
          consent: v2Consent,
          confirmedAt: DateTime.now().millisecondsSinceEpoch,
        );
        final health = await _remoteV2PublicJson(direct, attempt.healthUri);
        if (!_remoteStillCurrent(token, initial)) {
          throw const AxisApiError(
            409,
            'remote_instance_changed',
            'Local host identity changed; refresh before acting.',
          );
        }
        final proof = await _remoteV2PublicJson(direct, attempt.proofUri);
        v2Request = attempt.authorize(
          credential: token,
          healthSource: attempt.healthUri,
          health: health,
          proofSource: attempt.proofUri,
          proof: proof,
          now: DateTime.now().millisecondsSinceEpoch,
        );
        fresh = initial;
      } else {
        fresh = await _verifyAdminHost(token, {
          'capabilities': ['host-proof-v1', 'journal-proof-v1'],
        });
      }
      if (!_sameIdentity(initial, fresh) ||
          !_remoteStillCurrent(token, fresh)) {
        throw const AxisApiError(
          409,
          'remote_instance_changed',
          'Local host identity changed; refresh before acting.',
        );
      }
      final String? payload;
      if (v2Request != null) {
        if (v2Request.uri != base.resolve(path)) _remoteInvalidInput();
        payload = jsonEncode(
          v2Request.takeBody(
            destination: base.resolve(path),
            now: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      } else if (action != null) {
        final nonce = _remoteNonce(),
            now = DateTime.now().millisecondsSinceEpoch;
        final proof = _remoteSign(
          token,
          jsonEncode([
            'axis/host-remote-control/v1',
            fresh.runtime,
            fresh.instance,
            fresh.port,
            fresh.journal,
            nonce,
            now,
            action,
            binding!,
          ]),
        );
        payload = jsonEncode({
          'runtimeId': fresh.runtime,
          'instanceId': fresh.instance,
          'port': fresh.port,
          'journalId': fresh.journal,
          'nonce': nonce,
          'issuedAt': now,
          'action': action,
          'params': params!,
          'proof': proof,
        });
      } else {
        payload = null;
      }
      // Fresh client: no existing idle socket, no proxy, no redirects, no app
      // retry. The native HTTP loopback proof is not TLS; host validates the
      // signed current instance/journal/nonce again before any manager action.
      direct ??= _newRemoteDirectClient();
      _remoteControlClient = direct;
      final request = await direct
          .openUrl(method, base.resolve(path))
          .timeout(const Duration(seconds: 5));
      if (!_remoteStillCurrent(token, fresh)) {
        request.abort();
        throw const AxisApiError(
          409,
          'remote_instance_changed',
          'Local host identity changed; refresh before acting.',
        );
      }
      request.followRedirects = false;
      request.persistentConnection = false;
      dispatched = true; // writing headers/body can begin the actual send
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set('X-Axis-Journal-Id', fresh.journal!);
      if (payload != null) {
        request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        if (v2Consent?.renewalFixture == true) {
          final bytes = utf8.encode(payload);
          request.contentLength = bytes.length;
          request.add(bytes);
        } else {
          request.write(payload);
        }
      }
      final response = await request.close().timeout(
        const Duration(seconds: 7),
      );
      if (response.statusCode >= 300 && response.statusCode < 400) {
        throw const AxisApiError(
          409,
          'remote_outcome_unknown',
          'Remote action outcome is unknown; refresh status before acting.',
        );
      }
      final bytes = await _remoteResponseBytes(response)
          .timeout(const Duration(seconds: 7));
      if (!_remoteStillCurrent(token, fresh)) {
        throw const AxisApiError(
          409,
          'remote_outcome_unknown',
          'Remote action outcome is unknown; refresh status before acting.',
        );
      }
      final text = utf8.decode(bytes), decoded = jsonDecode(text);
      if (decoded is! Json || jsonEncode(decoded) != text) {
        _remoteInvalidReply();
      }
      if (response.statusCode != 200) {
        if (response.statusCode >= 400 &&
            response.statusCode < 500 &&
            _remoteKeys(decoded, {'error', 'message'}) &&
            decoded['error'] is String &&
            decoded['message'] is String) {
          final code = decoded['error'] as String;
          // A missing remote management route means old/unsupported helper.
          // Revoke alone can legitimately report an absent device (404), so
          // retain that rejection rather than downgrading a supported host.
          if (response.statusCode == 404 &&
              code == 'not_found' &&
              v2Consent != null) {
            // Missing V2 list does not discredit or disable existing V1
            // capabilities. A later explicit list request must reprove.
            throw const AxisApiError(
              404,
              'remote_unsupported',
              'Verified V2 device list is unavailable.',
            );
          }
          if (response.statusCode == 404 &&
              code == 'not_found' &&
              action != null &&
              action != 'revoke') {
            _remoteCapabilityInstance = fresh.instance;
            _remoteControlAdvertised = false;
            throw const AxisApiError(
              404,
              'remote_unsupported',
              'Update and reconnect the local Axis host to manage phone devices.',
            );
          }
          throw AxisApiError(
            response.statusCode,
            _remoteControlErrors.contains(code) ? code : 'remote_rejected',
            'Remote administration request was rejected.',
          );
        }
        throw const AxisApiError(
          503,
          'remote_outcome_unknown',
          'Remote action outcome is unknown; refresh status before acting.',
        );
      }
      if (v2Request != null) {
        return v2Request.acceptReply(
          source: base.resolve(path),
          response: decoded,
          now: DateTime.now().millisecondsSinceEpoch,
        ) as T;
      }
      return parse!(decoded, fresh);
    } catch (error) {
      // No server/transport text leaks to callers. Once a signed mutation was
      // dispatched malformed/missing reply is unknown, never safe to repeat.
      if (error is AxisApiError && _remoteSafeErrors.contains(error.code)) {
        if (error.code == 'remote_response_denied' && dispatched) {
          throw const AxisApiError(
            503,
            'remote_outcome_unknown',
            'Remote action outcome is unknown; refresh status before acting.',
          );
        }
        throw AxisApiError(
          error.status,
          error.code,
          _remoteSafeMessage(error.code),
        );
      }
      if (dispatched) {
        throw const AxisApiError(
          503,
          'remote_outcome_unknown',
          'Remote action outcome is unknown; refresh status before acting.',
        );
      }
      throw const AxisApiError(
        403,
        'remote_unverified',
        'Verify the local administrator connection first.',
      );
    } finally {
      direct?.close(force: true);
      if (identical(_remoteControlClient, direct)) _remoteControlClient = null;
      _remoteBusy = false;
    }
  }

  bool _remoteStillCurrent(String token, _ManagedIdentity identity) =>
      remoteControlSupported &&
      _token == token &&
      _verifiedRuntimeId == identity.runtime &&
      _verifiedInstanceId == identity.instance &&
      _verifiedJournalId == identity.journal &&
      base.port == identity.port;

  LocalInventoryScope? get localInventoryScope {
    final token = _token,
        runtime = _verifiedRuntimeId,
        instance = _verifiedInstanceId,
        journal = _verifiedJournalId;
    if (!_managedProofRequired ||
        token == null ||
        runtime == null ||
        instance == null ||
        journal == null ||
        _inventoryCapabilityInstance != instance) {
      return null;
    }
    return (
      runtimeId: runtime,
      instanceId: instance,
      port: base.port,
      journalId: journal,
    );
  }

  void cancelLocalModelInventory() {
    _inventoryGeneration++;
    _inventoryClient?.close(force: true);
    _inventoryClient = null;
  }

  Future<LocalModelInventory> localModelInventoryStatus() =>
      _localModelInventory(refresh: false);
  // This method is called only after explicit confirmation in the UI, never
  // by startup, polling, status details, or retries.
  Future<LocalModelInventory> refreshLocalModelInventory({
    required bool confirmed,
  }) {
    if (!confirmed) {
      throw const AxisApiError(
        403,
        'model_inventory_admin_denied',
        'Explicit local catalogue refresh required.',
      );
    }
    return _localModelInventory(refresh: true);
  }

  Future<LocalModelInventory> _localModelInventory({
    required bool refresh,
  }) async {
    final scope = localInventoryScope, token = _token;
    if (scope == null || token == null) {
      throw const AxisApiError(
        403,
        'model_inventory_admin_denied',
        'Verified local administrator required.',
      );
    }
    if (_inventoryBusy) {
      throw const AxisApiError(
        409,
        'model_inventory_busy',
        'Local directory read pending.',
      );
    }
    _inventoryBusy = true;
    final generation = _inventoryGeneration;
    bool current() =>
        _inventoryGeneration == generation &&
        localInventoryScope == scope &&
        _token == token;
    final action = refresh ? 'refresh' : 'status';
    HttpClient? direct;
    try {
      direct = _newRemoteDirectClient();
      _inventoryClient = direct;
      final verified = await _verifyAdminHost(token, {
        'capabilities': ['host-proof-v1', 'journal-proof-v1'],
      }, proofClient: direct);
      direct.close(force: true);
      if (!current() ||
          verified.instance != scope.instanceId ||
          verified.journal != scope.journalId) {
        throw const FormatException('Scope changed');
      }
      final nonce = _remoteNonce(), now = DateTime.now().millisecondsSinceEpoch;
      final proof = _remoteSign(
        token,
        jsonEncode([
          'axis/host-local-model-inventory/v1',
          scope.runtimeId,
          scope.instanceId,
          scope.port,
          scope.journalId,
          nonce,
          now,
          action,
          refresh ? [true] : [],
        ]),
      );
      final body = utf8.encode(
        jsonEncode({
          'runtimeId': scope.runtimeId,
          'instanceId': scope.instanceId,
          'port': scope.port,
          'journalId': scope.journalId,
          'nonce': nonce,
          'issuedAt': now,
          'action': action,
          'params': refresh ? {'confirm': true} : <String, Object>{},
          'proof': proof,
        }),
      );
      direct = _newRemoteDirectClient();
      _inventoryClient = direct;
      final request = await direct
          .postUrl(base.resolve('/api/host/local-model-inventory/$action'))
          .timeout(const Duration(seconds: 5));
      if (!current()) {
        request.abort();
        throw const FormatException('Scope changed');
      }
      request.followRedirects = false;
      request.persistentConnection = false;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set('X-Axis-Journal-Id', scope.journalId);
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      request.contentLength = body.length;
      request.add(body);
      final response = await request.close().timeout(
        const Duration(seconds: 7),
      );
      if (!current() || response.statusCode != 200) {
        throw const FormatException('Observation unavailable');
      }
      final bytes = await _remoteResponseBytes(
        response,
        maxBytes: 256 * 1024,
      ).timeout(const Duration(seconds: 7));
      final text = utf8.decode(bytes), decoded = jsonDecode(text);
      if (!current() || decoded is! Json || jsonEncode(decoded) != text) {
        throw const FormatException('Observation unavailable');
      }
      return LocalModelInventory.parse(decoded, scope);
    } catch (_) {
      throw const AxisApiError(
        503,
        'model_inventory_unavailable',
        'Local catalogue observation could not be confirmed.',
      );
    } finally {
      direct?.close(force: true);
      if (identical(_inventoryClient, direct)) _inventoryClient = null;
      _inventoryBusy = false;
    }
  }

  NativeQAHostScope? get nativeQAHostScope {
    final token = _token,
        runtime = _verifiedRuntimeId,
        instance = _verifiedInstanceId,
        journal = _verifiedJournalId;
    if (!_managedProofRequired ||
        token == null ||
        runtime == null ||
        instance == null ||
        journal == null ||
        _nativeQACapabilityInstance != instance) {
      return null;
    }
    return (
      runtimeId: runtime,
      instanceId: instance,
      port: base.port,
      journalId: journal,
    );
  }

  void cancelNativeQARequests() {
    _nativeQAGeneration++;
    _nativeQAClient?.close(force: true);
    _nativeQAClient = null;
  }

  // Explicit scoped fixed QA only, not a general AI execution endpoint.
  // Fresh anonymous health + identity proofs, no bearer to unverified host.
  Future<NativeQAResponse> nativeQA(
    NativeQAAction action,
    NativeQABinding binding, {
    required bool Function() scopeCurrent,
    bool confirmed = false,
  }) async {
    final token = _token, scope = nativeQAHostScope;
    if (scope == null ||
        scope != binding.host ||
        token == null ||
        !scopeCurrent() ||
        (action != NativeQAAction.status && !confirmed) ||
        _nativeQABusy) {
      throw const AxisApiError(
        403,
        'native_model_qa_denied',
        'Verified explicit native QA scope required.',
      );
    }
    _nativeQABusy = true;
    final generation = _nativeQAGeneration;
    bool current() =>
        _nativeQAGeneration == generation &&
        nativeQAHostScope == scope &&
        _token == token &&
        scopeCurrent();
    HttpClient? direct;
    try {
      direct = _newRemoteDirectClient();
      _nativeQAClient = direct;
      final health = await _remoteV2PublicJson(
        direct,
        base.resolve('/api/health'),
      );
      if (!current() ||
          health['capabilities'] is! List ||
          !(health['capabilities'] as List).contains('native-model-qa-v1') ||
          !(health['capabilities'] as List).contains('journal-proof-v1')) {
        throw const FormatException('No native QA capability');
      }
      final identity = await _verifyAdminHost(
        token,
        health,
        proofClient: direct,
      );
      if (!current() ||
          identity.runtime != scope.runtimeId ||
          identity.instance != scope.instanceId ||
          identity.journal != scope.journalId) {
        throw const FormatException('Scope changed');
      }
      direct.close(force: true);
      final data = utf8.encode(
        jsonEncode(
          binding.signed(
            action,
            token,
            _remoteNonce(),
            DateTime.now().millisecondsSinceEpoch,
          ),
        ),
      );
      direct = _newRemoteDirectClient();
      _nativeQAClient = direct;
      final request = await direct
          .postUrl(base.resolve('/api/host/native-model-qa/${action.name}'))
          .timeout(const Duration(seconds: 5));
      if (!current()) {
        request.abort();
        throw const FormatException('Scope changed');
      }
      request.followRedirects = false;
      request.persistentConnection = false;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set('X-Axis-Journal-Id', scope.journalId);
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      request.contentLength = data.length;
      request.add(data);
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      if (!current() || response.statusCode != 200) {
        throw const FormatException('Native QA unavailable');
      }
      final bytes = await _remoteResponseBytes(
        response,
        maxBytes: 8192,
      ).timeout(const Duration(seconds: 5));
      final text = utf8.decode(bytes), raw = jsonDecode(text);
      if (!current() || raw is! Json || jsonEncode(raw) != text) {
        throw const FormatException('Native QA scope changed');
      }
      return NativeQAResponse.parse(raw, binding, action);
    } catch (_) {
      // No transparent replay: unknown after a possibly received mutation.
      throw const AxisApiError(
        503,
        'native_model_qa_unknown',
        'Native QA outcome could not be confirmed. Inspect the original request.',
      );
    } finally {
      direct?.close(force: true);
      if (identical(_nativeQAClient, direct)) _nativeQAClient = null;
      _nativeQABusy = false;
    }
  }

  void close() {
    cancelLocalModelInventory();
    cancelNativeQARequests();
    _nativeQACapabilityInstance = null;
    _inventoryCapabilityInstance = null;
    _token = null;
    _managedProofRequired = false;
    _verifiedRuntimeId = null;
    _verifiedJournalId = null;
    _verifiedInstanceId = null;
    _remoteCapabilityInstance = null;
    _remoteControlAdvertised = null;
    _remoteControlClient?.close(force: true);
    _remoteControlClient = null;
    _client.close(force: true);
  }
}

final class _ManagedIdentity {
  const _ManagedIdentity(this.runtime, this.instance, this.port, this.journal);
  final String runtime, instance;
  final int port;
  final String? journal;
}

bool _sameIdentity(_ManagedIdentity a, _ManagedIdentity b) =>
    a.runtime == b.runtime &&
    a.instance == b.instance &&
    a.port == b.port &&
    a.journal == b.journal;
final _remoteHexPattern = RegExp(r'[0-9a-f]{64}');
final _remoteTokenPattern = RegExp(r'[A-Za-z0-9_-]{43}');
final _remoteInterfacePattern = RegExp(r'[A-Za-z0-9_.:-]{1,32}');
final _remoteUuidPattern = RegExp(
  r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
);
final _remoteReasonPattern = RegExp(r'[a-z_]{1,64}');
bool _remoteExact(RegExp pattern, Object? value) =>
    value is String && pattern.matchAsPrefix(value)?.end == value.length;
bool _remoteHex(Object? value) => _remoteExact(_remoteHexPattern, value);
bool _remoteInterface(Object? value) =>
    _remoteExact(_remoteInterfacePattern, value);
bool _remoteKeys(Object? value, Set<String> keys) =>
    value is Map &&
    value.length == keys.length &&
    value.keys.every(keys.contains);
bool _remotePort(Object? value) =>
    value is int && value >= 1024 && value <= 65535;
bool _remoteTime(Object? value) =>
    value is int && value > 0 && value <= 9007199254740991;
bool _remoteSecret(Object? value) {
  if (!_remoteExact(_remoteTokenPattern, value)) return false;
  try {
    final token = value as String;
    return base64Url.encode(base64Url.decode('$token=')).replaceAll('=', '') ==
        token;
  } catch (_) {
    return false;
  }
}

bool _remoteAddress(Object? value) {
  if (value is! String) return false;
  try {
    RemoteScope.fromJson({
      'endpoint': 'https://$value:1024',
      'tlsFingerprint': 'a' * 64,
      'runtimeId': 'b' * 64,
      'journalId': 'c' * 64,
    });
    return true;
  } catch (_) {
    return false;
  }
}

String _remoteSign(String token, String value) =>
    Hmac(sha256, utf8.encode(token)).convert(utf8.encode(value)).toString();
String _remoteNonce() {
  final random = Random.secure();
  return List.generate(
    32,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

Never _remoteInvalidInput() => throw const AxisApiError(
  400,
  'remote_invalid_input',
  'Select an exact private interface and confirm the action.',
);
Never _remoteInvalidReply() => throw const AxisApiError(
  502,
  'remote_response_denied',
  'Remote administration response could not be verified.',
);
const _remoteControlErrors = {
  'remote_control_denied',
  'remote_listener_busy',
  'remote_device_list_unavailable',
  'remote_listen_failed',
  'invalid_remote_binding',
  'invalid_remote_device',
  'unauthorized',
  'forbidden',
  'not_found',
  'journal_mismatch',
  'bad_json',
};
const _remoteSafeErrors = {
  ..._remoteControlErrors,
  'remote_invalid_input',
  'remote_response_denied',
  'remote_rejected',
  'remote_unverified',
  'remote_unsupported',
  'unverified_host',
  'remote_instance_changed',
  'remote_outcome_unknown',
  'remote_busy',
};
String _remoteSafeMessage(String code) => switch (code) {
  'remote_instance_changed' =>
    'Local host identity changed; reconnect before acting.',
  'remote_unsupported' =>
    'Update and reconnect the local Axis host to manage phone devices.',
  'remote_outcome_unknown' =>
    'Remote action outcome is unknown; refresh status before acting.',
  'remote_unverified' ||
  'unverified_host' => 'Verify the local administrator connection first.',
  'remote_busy' => 'Another remote administration request is pending.',
  'remote_device_list_unavailable' =>
    'Verified V2 device list is unavailable; refresh and review.',
  'remote_invalid_input' =>
    'Select an exact private interface and confirm the action.',
  _ => 'Remote administration request was rejected.',
};
Json _remoteStatusReply(Json reply, _ManagedIdentity identity) {
  final status = reply['status'];
  if (!_remoteKeys(reply, {'status'}) || status is! Json) _remoteInvalidReply();
  final state = status['state'];
  if (state == 'closed') {
    if (!_remoteKeys(status, {'state', 'reason'}) ||
        !_remoteExact(_remoteReasonPattern, status['reason'])) {
      _remoteInvalidReply();
    }
    return Json.unmodifiable(status);
  }
  if (!['starting', 'active', 'stopping'].contains(state)) {
    _remoteInvalidReply();
  }
  final expected = {
    'state',
    'interfaceName',
    'address',
    'port',
    if (state == 'active') 'scope',
    if (status.containsKey('reason')) 'reason',
  };
  if (!_remoteKeys(status, expected) ||
      !_remoteInterface(status['interfaceName']) ||
      !_remoteAddress(status['address']) ||
      !_remotePort(status['port']) ||
      (status.containsKey('reason') &&
          !_remoteExact(_remoteReasonPattern, status['reason']))) {
    _remoteInvalidReply();
  }
  if (state == 'active') {
    final raw = status['scope'];
    if (raw is! Json) _remoteInvalidReply();
    final RemoteScope scope;
    try {
      scope = RemoteScope.fromJson(raw);
    } catch (_) {
      _remoteInvalidReply();
    }
    if (scope.runtimeId != identity.runtime ||
        scope.journalId != identity.journal ||
        scope.host != status['address'] ||
        scope.port != status['port']) {
      _remoteInvalidReply();
    }
    return Json.unmodifiable({
      ...status,
      'scope': Json.unmodifiable(scope.toJson()),
    });
  }
  return Json.unmodifiable(status);
}

Json _remoteDevice(Object? raw, {required bool remoteOnly}) {
  if (raw is! Json ||
      !_remoteKeys(raw, {
        'id',
        'name',
        'role',
        'createdAt',
        'expiresAt',
        'revokedAt',
      }) ||
      !(isRemoteActorId(raw['id']) ||
          (!remoteOnly && _remoteExact(_remoteUuidPattern, raw['id']))) ||
      raw['role'] != 'approver' ||
      raw['name'] is! String ||
      (raw['name'] as String).isEmpty ||
      (raw['name'] as String).length > 64 ||
      RegExp(r'[\x00-\x1f\x7f]').hasMatch(raw['name'] as String) ||
      !_remoteTime(raw['createdAt']) ||
      !_remoteTime(raw['expiresAt']) ||
      (raw['expiresAt'] as int) - (raw['createdAt'] as int) != 86400000 ||
      (raw['revokedAt'] != null && !_remoteTime(raw['revokedAt']))) {
    _remoteInvalidReply();
  }
  return Json.unmodifiable(raw);
}

HttpClient _newRemoteDirectClient() => HttpClient()
  ..findProxy = ((_) => 'DIRECT')
  ..connectionTimeout = const Duration(seconds: 5);

// Public proof reads on the same managed direct client; no bearer, proxy,
// redirect, unbounded reply, or generic API reproof/second flight.
Future<Json> _remoteV2PublicJson(HttpClient direct, Uri uri) async {
  final request = await direct
      .openUrl('GET', uri)
      .timeout(const Duration(seconds: 5));
  request.followRedirects = false;
  final response = await request.close().timeout(const Duration(seconds: 7));
  if (response.statusCode != 200) _remoteInvalidReply();
  final bytes = await _remoteResponseBytes(
    response,
    maxBytes: 16384,
  ).timeout(const Duration(seconds: 7));
  final text = utf8.decode(bytes), decoded = jsonDecode(text);
  if (decoded is! Json || jsonEncode(decoded) != text) _remoteInvalidReply();
  return decoded;
}

Future<List<int>> _remoteResponseBytes(
  HttpClientResponse response, {
  int maxBytes = 1024 * 1024,
}) async {
  final bytes = <int>[];
  await for (final chunk in response) {
    if (bytes.length + chunk.length > maxBytes) _remoteInvalidReply();
    bytes.addAll(chunk);
  }
  return bytes;
}
