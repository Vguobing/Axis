// Isolated ADR0010 authenticated read-only session. The injected RemoteWire
// must enforce native pinning on every request and exact journal headers on
// authenticated routes. No live channel selection, storage, pair, POST,
// recovery mutation or fallback. Closing requires a new explicit session.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'native_remote_wire.dart';
import 'remote_contract.dart';
import 'remote_enrollment_v2.dart';

const _maxInt = 9007199254740991;
final _id = RegExp(r'[a-zA-Z0-9-]{1,128}');
final _handleId = RegExp(
  r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
);
bool _match(RegExp regex, Object? value) =>
    value is String && regex.matchAsPrefix(value)?.end == value.length;
bool _int(Object? value) => value is int && value >= 0 && value <= _maxInt;
bool _keys(Object? value, Set<String> keys) =>
    value is Map &&
    value.length == keys.length &&
    value.keys.every(keys.contains);
bool _objectList(Object? value, int max) =>
    value is List &&
    value.length <= max &&
    value.every((e) => e is Map<String, dynamic>);
Never _fail(String code) => throw RemoteTransportException(code);
Object? _freeze(Object? value) {
  if (value is Map<String, dynamic>) {
    return Map<String, dynamic>.unmodifiable(
      value.map((k, v) => MapEntry(k, _freeze(v))),
    );
  }
  if (value is List) {
    return List<Object?>.unmodifiable(value.map(_freeze));
  }
  return value;
}

final class RemoteV2Snapshot {
  const RemoteV2Snapshot._(
    this.scope,
    this.actorId,
    this.selectedSessionId,
    this.sequence,
    this.serverTime,
    this.body,
  );
  final RemoteScope scope;
  final String actorId;
  final String? selectedSessionId;
  final int sequence, serverTime;
  final Map<String, dynamic> body;
}

final class RemoteAuthenticatedV2 {
  RemoteAuthenticatedV2({
    required this.scope,
    required this.expectedActorId,
    required RemoteCredentialV2 credential,
    required this.nativePublicKey,
    required this.wire,
    required this.now,
    int minimumSequence = 0,
    this.timeout = const Duration(seconds: 7),
  }) : _credential = credential,
       _lastSequence = minimumSequence {
    if (credential.scope != scope ||
        credential.actorId != expectedActorId ||
        !_int(minimumSequence) ||
        timeout.inMilliseconds < 1 ||
        timeout.inMilliseconds > 30000) {
      _fail('invalid_input');
    }
  }
  final RemoteScope scope;
  final String expectedActorId, nativePublicKey;
  final RemoteWire wire;
  final Duration timeout;
  final int Function() now;
  RemoteCredentialV2? _credential;
  String? _handle;
  bool _closed = false, _busy = false, _opened = false, _actorVerified = false;
  bool? _renewalCapability;
  int _epoch = 0, _lastSequence, _lastLocalTime = -1, _lastServerTime = -1;
  Completer<void>? _pending;
  bool get isClosed => _closed;
  bool get isActorVerified => !_closed && _actorVerified;
  int get lastSequence => _lastSequence;

  void _available() {
    if (_closed) {
      _fail('closed');
    }
    if (_busy) {
      _fail('busy');
    }
  }

  void _live(int epoch) {
    if (_closed || epoch != _epoch) {
      _fail('closed');
    }
  }

  int _time() {
    final at = now();
    if (!_int(at) || at < _lastLocalTime) {
      _fail('clock_unavailable');
    }
    _lastLocalTime = at;
    return at;
  }

  RemoteCredentialV2 _validCredential() {
    final c = _credential;
    if (c == null || !c.isLiveAt(_time())) {
      _fail('credential_expired');
    }
    if (c.scope != scope || c.actorId != expectedActorId) {
      _fail('actor_denied');
    }
    return c;
  }

  Future<T> _wait<T>(Future<T> future, int epoch) async {
    final cancel = Completer<void>();
    _pending = cancel;
    if (_closed || epoch != _epoch) {
      cancel.complete();
    }
    try {
      final value = await Future.any<T>([
        future,
        cancel.future.then<T>((_) => _fail('closed')),
      ]).timeout(timeout, onTimeout: () => _fail('deadline'));
      _live(epoch);
      return value;
    } finally {
      if (identical(_pending, cancel)) {
        _pending = null;
      }
    }
  }

  Future<void> _release(String handle) async {
    try {
      await wire.close(handle).timeout(timeout);
    } catch (_) {}
  }

  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    _opened = false;
    _actorVerified = false;
    _epoch++;
    _credential = null;
    final pending = _pending;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
    final handle = _handle;
    _handle = null;
    if (handle != null) {
      await _release(handle);
    }
  }

  Future<T> _run<T>(Future<T> Function(int) work) async {
    _available();
    _busy = true;
    final epoch = _epoch;
    try {
      return await work(epoch);
    } catch (e) {
      await close();
      const safe = {
        'closed',
        'busy',
        'deadline',
        'invalid_input',
        'clock_unavailable',
        'credential_expired',
        'capability_denied',
        'actor_denied',
        'state_denied',
        'stale_state',
        'remote_rejected',
        'revoked_or_denied',
        'scope_denied',
        'network_denied',
        'trust_denied',
        'cancelled',
      };
      if (e is RemoteTransportException && safe.contains(e.code)) {
        rethrow;
      }
      _fail('network_denied');
    } finally {
      _busy = false;
    }
  }

  Future<RemoteWireResponse> _get(
    int epoch,
    String path, {
    String? bearer,
  }) async {
    _live(epoch);
    final handle = _handle;
    if (handle == null) {
      _fail('closed');
    }
    return _wait(
      wire.request(
        handle: handle,
        method: 'GET',
        path: path,
        bearer: bearer,
        timeoutMs: timeout.inMilliseconds,
      ),
      epoch,
    );
  }

  String _raw(RemoteWireResponse response, int max) {
    if (response.body.isEmpty || response.body.lengthInBytes > max) {
      _fail('state_denied');
    }
    try {
      return utf8.decode(Uint8List.fromList(response.body));
    } catch (_) {
      _fail('state_denied');
    }
  }

  Future<void> _preflight(int epoch) async {
    final c = _validCredential();
    final health = await _get(epoch, '/api/health');
    final identity = await _get(epoch, '/api/remote/identity');
    if (health.status != 200 || identity.status != 200) {
      _fail('capability_denied');
    }
    final RemoteVerifiedV2 pinned;
    try {
      pinned = RemoteVerifiedV2.fromPinnedResponses(
        nativeVerifiedScope: scope,
        health: _raw(health, 16384),
        identity: _raw(identity, 16384),
      );
    } catch (_) {
      _fail('capability_denied');
    }
    if (_renewalCapability != null &&
        _renewalCapability != pinned.renewalCapable) {
      _fail('capability_denied');
    }
    _renewalCapability = pinned.renewalCapable;
    // Credential parser rechecks exact current native installation fingerprint
    // and scope. This key is an injected trusted native read, not UI input.
    try {
      RemoteCredentialV2.parse(
        jsonEncode(c.toJson()),
        verified: pinned,
        nativePublicKey: nativePublicKey,
        now: _time(),
      );
    } catch (_) {
      _validCredential();
      _fail('scope_denied');
    }
    _validCredential();
    _live(epoch);
  }

  Future<void> open() async {
    _available();
    if (_opened || _handle != null) {
      _fail('invalid_input');
    }
    await _run<void>((epoch) async {
      _validCredential();
      final pending = wire.open(scope).then((handle) async {
        if (!_match(_handleId, handle)) {
          _fail('state_denied');
        }
        if (_closed || epoch != _epoch) {
          await _release(handle);
          _fail('closed');
        }
        _handle = handle;
        return handle;
      });
      await _wait(pending, epoch);
      await _preflight(epoch);
      _live(epoch);
      _opened = true;
    });
  }

  Future<RemoteV2Snapshot> readState({String? sessionId}) async {
    _available();
    if (!_opened || (sessionId != null && !_match(_id, sessionId))) {
      _fail('invalid_input');
    }
    return _run((epoch) async {
      _actorVerified = false;
      await _preflight(epoch);
      final c = _validCredential();
      final response = await _get(
        epoch,
        sessionId == null ? '/api/state' : '/api/state?sessionId=$sessionId',
        bearer: c.token,
      );
      if (response.status != 200) {
        if (response.status == 401 || response.status == 403) {
          _fail('revoked_or_denied');
        }
        if (response.status == 409) {
          _fail('scope_denied');
        }
        _fail('remote_rejected');
      }
      final snapshot = _parse(response, sessionId);
      // State envelope contains no journal field. Do not invent one: validate
      // an additional fresh public identity/health under the same pin and
      // relying on journal-bound authenticated transport to prevent mismatch.
      await _preflight(epoch);
      _validCredential();
      _live(epoch);
      if (snapshot.sequence < _lastSequence ||
          snapshot.serverTime < _lastServerTime) {
        _fail('stale_state');
      }
      _lastSequence = snapshot.sequence;
      _lastServerTime = snapshot.serverTime;
      _actorVerified = true;
      return snapshot;
    });
  }

  RemoteV2Snapshot _parse(RemoteWireResponse response, String? requested) {
    final Map<String, dynamic> data;
    try {
      final raw = _raw(response, 1024 * 1024), decoded = jsonDecode(raw);
      // Host emits compact JSON.stringify. Exact canonical intake prevents
      // last-value-wins duplicate fields, even in nested objects.
      if (decoded is! Map<String, dynamic> || jsonEncode(decoded) != raw) {
        _fail('state_denied');
      }
      data = decoded;
    } catch (_) {
      _fail('state_denied');
    }
    if (!_keys(data, {
          'device',
          'sessions',
          'actions',
          'events',
          'sequence',
          'serverTime',
          'workbench',
        }) ||
        !_int(data['sequence']) ||
        !_int(data['serverTime']) ||
        !_objectList(data['sessions'], 100) ||
        !_objectList(data['actions'], 200) ||
        !_objectList(data['events'], 200)) {
      _fail('state_denied');
    }
    final device = data['device'];
    if (!_keys(device, {'id', 'name', 'role'}) ||
        device['id'] != expectedActorId ||
        device['role'] != 'approver' ||
        device['name'] is! String ||
        (device['name'] as String).trim().isEmpty) {
      _fail('actor_denied');
    }
    final w = data['workbench'];
    if (!_keys(w, {
          'mode',
          'modelCalls',
          'projects',
          'sessions',
          'selectedSessionId',
          'messages',
          'actions',
        }) ||
        w['mode'] != 'scripted-demo' ||
        w['modelCalls'] is! int ||
        w['modelCalls'] != 0 ||
        !_objectList(w['projects'], 50) ||
        !_objectList(w['sessions'], 100) ||
        !_objectList(w['messages'], 100) ||
        !_objectList(w['actions'], 50)) {
      _fail('state_denied');
    }
    final selected = w['selectedSessionId'];
    if (selected != null && !_match(_id, selected) ||
        requested != null && selected != requested) {
      _fail('state_denied');
    }
    final projectIds = <String>{}, sessionIds = <String>{};
    for (final p in w['projects'] as List) {
      if (!_match(_id, p['id']) || !projectIds.add(p['id'] as String)) {
        _fail('state_denied');
      }
    }
    for (final s in w['sessions'] as List) {
      if (!_match(_id, s['id']) ||
          !sessionIds.add(s['id'] as String) ||
          !projectIds.contains(s['projectId'])) {
        _fail('state_denied');
      }
    }
    if (selected == null
        ? sessionIds.isNotEmpty
        : !sessionIds.contains(selected)) {
      _fail('state_denied');
    }
    var previous = 0;
    for (final m in w['messages'] as List) {
      if (selected == null ||
          m['sessionId'] != selected ||
          !_int(m['seq']) ||
          m['seq'] <= previous) {
        _fail('state_denied');
      }
      previous = m['seq'] as int;
    }
    for (final a in w['actions'] as List) {
      if (selected == null || a['sessionId'] != selected) {
        _fail('state_denied');
      }
    }
    previous = 0;
    for (final event in data['events'] as List) {
      if (!_int(event['seq']) ||
          event['seq'] <= previous ||
          event['seq'] > data['sequence']) {
        _fail('state_denied');
      }
      previous = event['seq'] as int;
    }
    if (previous != data['sequence']) {
      _fail('state_denied');
    }
    return RemoteV2Snapshot._(
      scope,
      expectedActorId,
      selected as String?,
      data['sequence'] as int,
      data['serverTime'] as int,
      _freeze(data) as Map<String, dynamic>,
    );
  }
}
