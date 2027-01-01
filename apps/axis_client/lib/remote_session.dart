import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'axis_api.dart' show AxisHistoryPage, AxisApiError;
import 'native_remote_wire.dart';
import 'remote_contract.dart';
import 'remote_credentials.dart';
export 'remote_contract.dart';

const _maxSafeInt = 9007199254740991;
final _handlePattern = RegExp(
  r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
);
final _tokenPattern = RegExp(r'[A-Za-z0-9_-]{43}');
final _idPattern = RegExp(r'[a-zA-Z0-9-]{1,128}');
final _requestPattern = RegExp(r'[a-zA-Z0-9_-]{16,128}');
final _decisionKey = RegExp(r'[a-zA-Z0-9_-]{1,128}');
final _digestPattern = RegExp(r'[0-9a-f]{64}');
final _statePath = RegExp(r'/api/state(?:\?sessionId=[a-zA-Z0-9-]{1,128})?');
final _messagePath = RegExp(r'/api/sessions/([a-zA-Z0-9-]{1,128})/messages');
final _decisionPath = RegExp(r'/api/actions/([a-zA-Z0-9-]{1,128})/decisions');
const _errorCodes = {
  'invalid_input',
  'busy',
  'stale_handle',
  'closed',
  'cancelled',
  'deadline',
  'trust_denied',
  'redirect_denied',
  'request_denied',
  'response_denied',
  'network_denied',
  'identity_denied',
  'enrollment_denied',
  'actor_denied',
  'pair_already_attempted',
  'invitation_expired',
  'outcome_unknown',
};
bool _exact(RegExp pattern, Object? value) =>
    value is String && pattern.matchAsPrefix(value)?.end == value.length;
bool _keys(Object? value, Set<String> keys) =>
    value is Map &&
    value.length == keys.length &&
    value.keys.every(keys.contains);
bool _safeInt(Object? value, {int min = 0}) =>
    value is int && value >= min && value <= _maxSafeInt;
bool _name(Object? value) =>
    value is String &&
    value.trim().isNotEmpty &&
    value.length <= 64 &&
    !RegExp(r'[\x00-\x1f\x7f]').hasMatch(value);
bool _text(Object? value, int max) =>
    value is String &&
    value.trim().isNotEmpty &&
    value.length <= max &&
    !RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]').hasMatch(value);
bool _secret(Object? value) {
  if (!_exact(_tokenPattern, value)) return false;
  try {
    final token = value as String;
    return base64Url.encode(base64Url.decode('$token=')).replaceAll('=', '') ==
        token;
  } on FormatException {
    return false;
  }
}

Never _fail(String code) => throw RemoteTransportException(code);
Never _bad() => _fail('invalid_input');
int _clock() => DateTime.now().millisecondsSinceEpoch;

/// One scope, one native handle, one actor. This controller deliberately has no
/// Keychain, UI, outbox or production entry point. Callers own immutable stable
/// operation IDs and must reconcile unknown outcomes; nothing auto-retries.
final class RemoteSession {
  RemoteSession({
    required this.scope,
    required this.wire,
    this.timeout = const Duration(seconds: 7),
    int Function()? now,
  }) : _now = now ?? _clock {
    try {
      RemoteScope.fromJson(scope.toJson());
    } on FormatException {
      _bad();
    }
    if (timeout.inMilliseconds < 1 || timeout.inMilliseconds > 30000) _bad();
  }
  final RemoteScope scope;
  final RemoteWire wire;
  final Duration timeout;
  final int Function() _now;
  Completer<void>? _pendingWait;
  String? _handle, _actorId, _token, _historySessionId;
  int? _credentialCreatedAt, _credentialExpiresAt;
  int _epoch = 0;
  bool _closed = false,
      _opened = false,
      _busy = false,
      _pairAttempted = false,
      _actorVerified = false;
  bool _historyCapabilityChecked = false, _historySupported = false;
  bool get historyCapabilityChecked => _historyCapabilityChecked;
  // The UI keeps the last verified capability while a state refresh is in
  // flight. Each actual read still requires actor verification separately.
  bool get historySupported => !_closed && _historySupported;
  String? get actorId => _actorId;
  bool get isActorVerified => _actorVerified;
  bool get isClosed => _closed;
  bool get isOpen => _opened && !_closed;
  bool get isBusy => _busy;
  // Conservatively true from immediately before the first pairing POST; stays
  // true even after close. False guarantees this session did not send a pair.
  bool get pairingMayHaveBeenSubmitted => _pairAttempted;

  void _checkEpoch(int epoch) {
    if (_closed || epoch != _epoch) _fail('closed');
  }

  void _available({bool requireOpen = true}) {
    if (_closed) _fail('closed');
    if (_busy) _fail('busy');
    if (requireOpen && !_opened) _bad();
  }

  Future<T> _wait<T>(Future<T> future, int epoch) async {
    // Single-flight means only one active await. Avoid attaching a permanent
    // listener to a lifetime future on every state poll. Even if the caller
    // closed synchronously while constructing `future`, subscribe to the late
    // result/error and reject the operation without publishing it.
    final cancelled = Completer<void>();
    _pendingWait = cancelled;
    if (_closed || epoch != _epoch) cancelled.complete();
    try {
      final result = await Future.any<T>([
        future,
        cancelled.future.then<T>((_) => _fail('closed')),
      ]).timeout(timeout, onTimeout: () => _fail('deadline'));
      _checkEpoch(epoch);
      return result;
    } finally {
      if (identical(_pendingWait, cancelled)) _pendingWait = null;
    }
  }

  Future<T> _run<T>(
    Future<T> Function(int) operation, {
    bool requireOpen = true,
    bool preserveReadErrors = false,
  }) async {
    _available(requireOpen: requireOpen);
    _busy = true;
    final epoch = _epoch;
    try {
      return await operation(epoch);
    } catch (error) {
      // An authenticated GET rejection or invalid page never describes a
      // mutation outcome. Retain the connection for ordinary read failures;
      // identity, expiry and transport failures still fail closed.
      if (preserveReadErrors && error is AxisApiError) rethrow;
      await close();
      if (error is RemoteTransportException &&
          _errorCodes.contains(error.code)) {
        rethrow;
      }
      if (error is RemoteCredentialException) {
        if (isSafeRemoteCredentialErrorCode(error.code)) rethrow;
        throw const RemoteCredentialException('storage_denied');
      }
      // Unclassified exceptions are not evidence of transient connectivity.
      _fail('request_denied');
    } finally {
      _busy = false;
    }
  }

  Future<void> _release(String handle) async {
    // A local session remains permanently closed even when a platform reports
    // stale/failed handle cleanup. No reuse or automatic reopen follows.
    try {
      await wire.close(handle).timeout(timeout);
    } catch (_) {}
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _opened = false;
    _epoch++;
    _actorVerified = false;
    _historySupported = false;
    _historySessionId = null;
    _actorId = null;
    _token = null;
    _credentialCreatedAt = null;
    _credentialExpiresAt = null;
    final handle = _handle;
    _handle = null;
    final waiting = _pendingWait;
    if (waiting != null && !waiting.isCompleted) waiting.complete();
    if (handle != null) await _release(handle);
  }

  Future<void> open() async {
    _available(requireOpen: false);
    if (_handle != null) _bad();
    await _run<void>((epoch) async {
      final pending = wire.open(scope).then((handle) async {
        if (!_exact(_handlePattern, handle)) _fail('response_denied');
        // close/timeout may finish before native open returns. Release the
        // exact late handle without ever publishing it or sending a request.
        if (_closed || epoch != _epoch) {
          await _release(handle);
          _fail('closed');
        }
        _handle = handle;
        return handle;
      });
      await _wait(pending, epoch);
      await _identity(epoch);
      _checkEpoch(epoch);
      _opened = true;
    }, requireOpen: false);
  }

  int _currentTime() {
    final value = _now();
    if (!_safeInt(value, min: 1)) _bad();
    return value;
  }

  Uint8List _encode(Map<String, dynamic> value) {
    try {
      final bytes = Uint8List.fromList(utf8.encode(jsonEncode(value)));
      if (bytes.isEmpty || bytes.lengthInBytes > 16 * 1024) _bad();
      return bytes;
    } catch (_) {
      _bad();
    }
  }

  Map<String, dynamic> _decode(Uint8List bytes) {
    if (bytes.isEmpty || bytes.lengthInBytes > 1024 * 1024) {
      _fail('response_denied');
    }
    try {
      final data = jsonDecode(utf8.decode(bytes));
      if (data is Map<String, dynamic>) return data;
    } catch (_) {}
    _fail('response_denied');
  }

  Future<RemoteResponse> _single(
    int epoch,
    String method,
    String path, {
    Uint8List? body,
    String? token,
    bool historyRead = false,
  }) async {
    _checkEpoch(epoch);
    final handle = _handle;
    if (handle == null) _bad();
    final reply = await _wait(
      wire.request(
        handle: handle,
        method: method,
        path: path,
        body: body == null ? null : Uint8List.fromList(body),
        bearer: token,
        timeoutMs: timeout.inMilliseconds,
      ),
      epoch,
    );
    final status = reply.status;
    if (status >= 500 && status <= 599) {
      if (historyRead) {
        return RemoteResponse(status, {'error': 'history_read_failed'});
      }
      _fail('outcome_unknown');
    }
    if (status < 200 || status >= 500 || (status >= 300 && status < 400)) {
      _fail('response_denied');
    }
    final result = _decode(reply.body);
    // Host encodes exact JSON.stringify with no extra whitespace. On the two
    // credential-establishing replies reject duplicate keys/ambiguous JSON
    // instead of trusting jsonDecode's last-value-wins semantics. Do not
    // constrain arbitrary Unicode message/state payloads this way.
    if (status < 300 &&
        (path == '/api/remote/identity' ||
            path == '/api/remote/pair' ||
            (historyRead && path == '/api/health')) &&
        utf8.decode(reply.body) != jsonEncode(result)) {
      _fail('response_denied');
    }
    if (status >= 400) {
      // Fixed local errors only; never propagate arbitrary native/host messages.
      if (!(_keys(result, {'error'}) || _keys(result, {'error', 'message'})) ||
          result['error'] is! String ||
          (result.containsKey('message') && result['message'] is! String)) {
        _fail('response_denied');
      }
      if (historyRead && status == 404) {
        return RemoteResponse(status, {
          'error': result['error'] == 'session_not_found'
              ? 'session_not_found'
              : 'not_found',
        });
      }
      return RemoteResponse(status, {'error': 'remote_rejected'});
    }
    return RemoteResponse(status, result);
  }

  Future<void> _identity(int epoch) async {
    final reply = await _single(epoch, 'GET', '/api/remote/identity');
    if (reply.status != 200 ||
        !_keys(reply.body, {'runtimeId', 'journalId', 'tlsFingerprint'}) ||
        reply.body['runtimeId'] != scope.runtimeId ||
        reply.body['journalId'] != scope.journalId ||
        reply.body['tlsFingerprint'] != scope.tlsFingerprint) {
      _fail('identity_denied');
    }
  }

  Future<RemoteResponse> pair(
    RemoteInvitation invitation, {
    required String name,
  }) async {
    _available();
    if (_pairAttempted || _token != null) _fail('pair_already_attempted');
    if (invitation.scope != scope ||
        !_name(name) ||
        !invitation.isLiveAt(_currentTime())) {
      _bad();
    }
    final bytes = _encode({'invitation': invitation.toJson(), 'name': name});
    return _run((epoch) async {
      await _identity(epoch);
      if (!invitation.isLiveAt(_currentTime())) _fail('invitation_expired');
      _pairAttempted =
          true; // submitted once; even a lost response cannot retry
      final reply = await _single(
        epoch,
        'POST',
        '/api/remote/pair',
        body: bytes,
      );
      if (reply.status >= 400) {
        await close();
        return reply;
      }
      final device = reply.body['device'];
      final token = reply.body['token'];
      final now = _currentTime();
      if (reply.status != 201 ||
          !_keys(reply.body, {'device', 'token'}) ||
          device is! Map<String, dynamic> ||
          !_keys(device, {
            'id',
            'name',
            'role',
            'createdAt',
            'expiresAt',
            'revokedAt',
          }) ||
          !isRemoteActorId(device['id']) ||
          device['role'] != 'approver' ||
          device['name'] != name ||
          !_safeInt(device['createdAt'], min: 1) ||
          !_safeInt(device['expiresAt'], min: 1) ||
          device['revokedAt'] != null ||
          !_secret(token)) {
        _fail('enrollment_denied');
      }
      final created = device['createdAt'] as int,
          expires = device['expiresAt'] as int;
      if (created > now || expires != created + 86400000 || expires <= now) {
        _fail('enrollment_denied');
      }
      _checkEpoch(epoch);
      _actorId = device['id'] as String;
      _token = token as String;
      _credentialCreatedAt = created;
      _credentialExpiresAt = expires;
      _actorVerified = false;
      return reply;
    });
  }

  Future<RemoteResponse> restore({
    required String actorId,
    required String token,
  }) async {
    _available();
    if (_actorId != null ||
        _token != null ||
        _pairAttempted ||
        !isRemoteActorId(actorId) ||
        !_secret(token)) {
      _bad();
    }
    // A saved opaque credential establishes only a provisional binding. State
    // must authenticate that exact previously saved actor before any mutation.
    return _run((epoch) async {
      _actorId = actorId;
      _token = token;
      _actorVerified = false;
      return _state(epoch, '/api/state');
    });
  }

  // Explicit user action only; no automatic Keychain load and no fallback to
  // a different credential/scope. Legacy raw restore deliberately has no
  // lifetime metadata and therefore can never be saved by this controller.
  Future<RemoteResponse?> restoreCredentials(
    RemoteCredentialsStore store,
  ) async {
    _available();
    if (_actorId != null || _token != null || _pairAttempted) _bad();
    return _run((epoch) async {
      final record = await _wait(store.load(), epoch);
      if (record == null) return null;
      if (record.scope != scope) {
        throw const RemoteCredentialException('conflict');
      }
      if (!record.isLiveAt(_currentTime())) {
        throw const RemoteCredentialException('expired');
      }
      _checkEpoch(epoch);
      _actorId = record.actorId;
      _token = record.token;
      _credentialCreatedAt = record.createdAt;
      _credentialExpiresAt = record.expiresAt;
      _actorVerified = false;
      return _state(epoch, '/api/state');
    });
  }

  Future<void> saveCredentials(
    RemoteCredentialsStore store, {
    required bool consent,
  }) async {
    _available();
    if (!consent ||
        !_actorVerified ||
        _actorId == null ||
        _token == null ||
        _credentialCreatedAt == null ||
        _credentialExpiresAt == null) {
      throw const RemoteCredentialException('invalid_input');
    }
    await _run<void>((epoch) async {
      _checkCredentialExpiry();
      // Do not persist merely because a prior pair or state succeeded. Recheck
      // the exact actor under fresh public identity immediately before saving.
      final verified = await _state(epoch, '/api/state');
      if (verified.status != 200 || !_actorVerified) {
        throw const RemoteCredentialException('storage_denied');
      }
      _checkEpoch(epoch);
      final record = RemoteCredentialRecord.fromJson({
        'version': 1,
        ...scope.toJson(),
        'actorId': _actorId,
        'role': 'approver',
        'createdAt': _credentialCreatedAt,
        'expiresAt': _credentialExpiresAt,
        'token': _token,
      }, now: _currentTime());
      // Explicit user-consented native save may commit just before close or
      // deadline. Ignore late result, never auto-forget or retry the write.
      await _wait(store.save(record), epoch);
    });
  }

  void _checkCredentialExpiry() {
    final created = _credentialCreatedAt, expires = _credentialExpiresAt;
    if (created == null && expires == null) {
      return; // historical raw restore; no persistence
    }
    final now = _currentTime();
    if (created == null ||
        expires == null ||
        created > now ||
        expires <= now ||
        expires - created != 86400000) {
      throw const RemoteCredentialException('expired');
    }
  }

  Future<RemoteResponse> state({String? sessionId}) => request(
    'GET',
    sessionId == null ? '/api/state' : '/api/state?sessionId=$sessionId',
  );
  Future<RemoteResponse> _state(int epoch, String path) async {
    final token = _token, actor = _actorId;
    if (token == null || actor == null) _bad();
    _actorVerified = false;
    _checkCredentialExpiry();
    await _identity(epoch);
    _checkCredentialExpiry();
    final reply = await _single(epoch, 'GET', path, token: token);
    if (reply.status >= 400) {
      if ([401, 403, 409].contains(reply.status)) await close();
      return reply;
    }
    final snapshot = reply.body,
        device = snapshot['device'],
        workbench = snapshot['workbench'];
    if (reply.status != 200 ||
        !_keys(snapshot, {
          'device',
          'sessions',
          'actions',
          'events',
          'sequence',
          'serverTime',
          'workbench',
        }) ||
        device is! Map ||
        !_keys(device, {'id', 'name', 'role'}) ||
        device['id'] != actor ||
        device['role'] != 'approver' ||
        !_name(device['name']) ||
        [
          'sessions',
          'actions',
          'events',
        ].any((key) => !_objectList(snapshot[key])) ||
        !_safeInt(snapshot['sequence']) ||
        !_safeInt(snapshot['serverTime'], min: 1) ||
        workbench is! Map ||
        !_keys(workbench, {
          'mode',
          'modelCalls',
          'projects',
          'sessions',
          'selectedSessionId',
          'messages',
          'actions',
        }) ||
        workbench['mode'] != 'scripted-demo' ||
        workbench['modelCalls'] is! int ||
        workbench['modelCalls'] != 0 ||
        [
          'projects',
          'sessions',
          'messages',
          'actions',
        ].any((key) => !_objectList(workbench[key])) ||
        (workbench['selectedSessionId'] != null &&
            !_exact(_idPattern, workbench['selectedSessionId']))) {
      _fail('actor_denied');
    }
    _checkEpoch(epoch);
    _actorVerified = true;
    _historySessionId = workbench['selectedSessionId'] as String?;
    return reply;
  }

  /// Discover the optional history route only after the exact actor and state
  /// were verified. An old host's two-field health remains an ordinary healthy
  /// connection without pagination. Re-check only on a new session.
  Future<bool> discoverHistory() async {
    _available();
    if (!_actorVerified || _token == null || _actorId == null) _bad();
    if (_historyCapabilityChecked) return historySupported;
    _historyCapabilityChecked = true;
    return _run((epoch) async {
      _checkCredentialExpiry();
      await _identity(epoch);
      _checkCredentialExpiry();
      try {
        // Public health carries neither the actor bearer nor a request body.
        final reply = await _single(
          epoch,
          'GET',
          '/api/health',
          historyRead: true,
        );
        _checkEpoch(epoch);
        _historySupported =
            reply.status == 200 &&
            _keys(reply.body, {'ok', 'transport', 'capabilities'}) &&
            reply.body['ok'] == true &&
            reply.body['transport'] == 'synthetic-remote-tls-v1' &&
            reply.body['capabilities'] is List &&
            (reply.body['capabilities'] as List).length == 1 &&
            (reply.body['capabilities'] as List).single == 'history-v1';
      } on RemoteTransportException catch (error) {
        // A malformed optional metadata reply is not evidence that the
        // verified state failed. Disable only this capability, do not retry.
        if (error.code != 'response_denied') rethrow;
        _checkEpoch(epoch);
      }
      return historySupported;
    });
  }

  /// A bounded historical observation of only the currently verified
  /// selected session. The caller cannot bypass scope or capability checks
  /// via request(); never creates an outbox entry or retries.
  Future<AxisHistoryPage> history(
    String sessionId,
    int beforeSeq,
    int limit,
  ) async {
    _available();
    if (!_actorVerified ||
        _token == null ||
        _actorId == null ||
        _historySessionId != sessionId ||
        !AxisHistoryPage.validId(sessionId) ||
        !AxisHistoryPage.validSeq(beforeSeq) ||
        limit < 1 ||
        limit > 50) {
      _bad();
    }
    if (!historySupported) {
      throw const AxisApiError(
        404,
        'history_unavailable',
        'History unavailable.',
      );
    }
    final token = _token!, actor = _actorId!;
    return _run((epoch) async {
      _checkCredentialExpiry();
      await _identity(epoch);
      _checkCredentialExpiry();
      if (!_actorVerified ||
          actor != _actorId ||
          token != _token ||
          sessionId != _historySessionId) {
        _fail('actor_denied');
      }
      final reply = await _single(
        epoch,
        'GET',
        '/api/sessions/$sessionId/history?beforeSeq=$beforeSeq&limit=$limit',
        token: token,
        historyRead: true,
      );
      if ([401, 403, 409].contains(reply.status)) {
        await close();
      }
      if (reply.status >= 400) {
        final code = reply.body['error'] as String;
        if (reply.status == 404 && code == 'not_found') {
          _historySupported = false;
        }
        throw AxisApiError(reply.status, code, 'History read rejected.');
      }
      try {
        if (reply.status != 200) throw const FormatException();
        final result = AxisHistoryPage.parse(
          reply.body,
          sessionId,
          beforeSeq,
          limit,
        );
        _checkEpoch(epoch);
        return result;
      } on FormatException {
        throw const AxisApiError(
          422,
          'history_invalid_page',
          'Invalid history page.',
        );
      }
    }, preserveReadErrors: true);
  }

  bool _objectList(Object? data) =>
      data is List && data.every((entry) => entry is Map<String, dynamic>);

  Future<RemoteResponse> request(
    String method,
    String path, {
    Map<String, dynamic>? data,
  }) async {
    _available();
    if (_token == null || _actorId == null) _bad();
    if (method == 'GET' && _exact(_statePath, path) && data == null) {
      return _run((epoch) => _state(epoch, path));
    }
    final message = _messagePath.matchAsPrefix(path),
        decision = _decisionPath.matchAsPrefix(path);
    final isMessage = message?.end == path.length,
        isDecision = decision?.end == path.length,
        isRecovery = path == '/api/recovery/lookup';
    if (method != 'POST' ||
        !_actorVerified ||
        data == null ||
        !(isMessage || isDecision || isRecovery)) {
      _bad();
    }
    // Snapshot bytes before any await or public identity exchange; validate and
    // subsequently compare receipts against this exact immutable representation.
    final payload = _encode(data), binding = _decode(payload);
    if (isMessage) {
      if (!_keys(binding, {'requestId', 'body'}) ||
          !_exact(_requestPattern, binding['requestId']) ||
          !_text(binding['body'], 2000)) {
        _bad();
      }
    } else if (isDecision) {
      if (!_decisionBinding(binding)) _bad();
    } else if (!_recoveryBinding(binding)) {
      _bad();
    }
    final token = _token!, actor = _actorId!;
    return _run((epoch) async {
      _checkCredentialExpiry();
      await _identity(epoch);
      _checkCredentialExpiry();
      final reply = await _single(
        epoch,
        method,
        path,
        body: payload,
        token: token,
      );
      if (reply.status >= 400) {
        if ([401, 403, 409].contains(reply.status)) await close();
        return reply;
      }
      if (isMessage) {
        if (reply.status != 201 ||
            !_messageResult(reply.body, message!.group(1)!)) {
          _fail('response_denied');
        }
      } else if (isDecision) {
        if (reply.status != 200 ||
            !_decisionResult(reply.body, decision!.group(1)!, binding, actor)) {
          _fail('response_denied');
        }
      } else if (reply.status != 200 ||
          !_recoveryResult(reply.body, binding, actor)) {
        _fail('response_denied');
      }
      return reply;
    });
  }

  bool _decisionBinding(Map<String, dynamic> body) =>
      _keys(body, {'decisionId', 'revision', 'digest', 'choice'}) &&
      _exact(_decisionKey, body['decisionId']) &&
      _safeInt(body['revision'], min: 1) &&
      _exact(_digestPattern, body['digest']) &&
      ['approve', 'reject'].contains(body['choice']);
  bool _recoveryBinding(Map<String, dynamic> body) {
    if (body['type'] == 'workspace') {
      return _keys(body, {'type', 'requestId', 'kind', 'target', 'digest'}) &&
          body['kind'] == 'message' &&
          _exact(_requestPattern, body['requestId']) &&
          _exact(_idPattern, body['target']) &&
          _exact(_digestPattern, body['digest']);
    }
    if (body['type'] != 'decision' ||
        !_keys(body, {
          'type',
          'decisionId',
          'actionId',
          'revision',
          'digest',
          'choice',
        }) ||
        !_exact(_idPattern, body['actionId'])) {
      return false;
    }
    return _decisionBinding({
      for (final key in ['decisionId', 'revision', 'digest', 'choice'])
        key: body[key],
    });
  }

  bool _messageResult(Map<String, dynamic> body, String target) =>
      _keys(body, {'sessionId', 'messageId', 'replyId', 'replayed'}) &&
      body['sessionId'] == target &&
      _exact(_idPattern, body['messageId']) &&
      _exact(_idPattern, body['replyId']) &&
      body['messageId'] != body['replyId'] &&
      body['replayed'] is bool;
  bool _decisionResult(
    Map<String, dynamic> result,
    String target,
    Map<String, dynamic> binding,
    String actor,
  ) =>
      _keys(result, {
        'id',
        'sessionId',
        'kind',
        'title',
        'description',
        'revision',
        'digest',
        'status',
        'createdAt',
        'decidedAt',
        'decidedBy',
        'effectCount',
        'replayed',
      }) &&
      result['id'] == target &&
      _exact(_idPattern, result['sessionId']) &&
      result['kind'] == 'demo_marker' &&
      _text(result['title'], 512) &&
      _text(result['description'], 2000) &&
      result['revision'] is int &&
      result['revision'] == binding['revision'] &&
      result['digest'] == binding['digest'] &&
      result['status'] ==
          (binding['choice'] == 'approve' ? 'succeeded' : 'rejected') &&
      result['effectCount'] is int &&
      result['effectCount'] == (binding['choice'] == 'approve' ? 1 : 0) &&
      _safeInt(result['createdAt'], min: 1) &&
      _safeInt(result['decidedAt'], min: 1) &&
      (result['decidedAt'] as int) >= (result['createdAt'] as int) &&
      result['decidedBy'] == actor &&
      result['replayed'] is bool;
  bool _recoveryResult(
    Map<String, dynamic> reply,
    Map<String, dynamic> binding,
    String actor,
  ) {
    if (['not_recorded', 'conflict'].contains(reply['state'])) {
      return _keys(reply, {'state'});
    }
    final result = reply['result'];
    if (reply['state'] != 'committed' ||
        !_keys(reply, {'state', 'result'}) ||
        result is! Map<String, dynamic> ||
        result['replayed'] != true) {
      return false;
    }
    return binding['type'] == 'workspace'
        ? _messageResult(result, binding['target'] as String)
        : _decisionResult(
            result,
            binding['actionId'] as String,
            binding,
            actor,
          );
  }
}
