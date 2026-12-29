// Isolated remote client contract; no production AxisApi or device wiring.
// Production-blocked: stalled pre-HTTP TLS native FD cancellation is not
// reliable in the current Dart SDK (see close and opt-in stalled TLS tests).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'remote_der.dart';

const _scopeKeys = {'endpoint', 'tlsFingerprint', 'runtimeId', 'journalId'};
const _invitationKeys = {'v', ..._scopeKeys, 'code', 'expiresAt'};
const _maxBytes = 16 * 1024;
const _maxResponse = 1024 * 1024;
const _maxSafeInteger = 9007199254740991;
final _hex = RegExp(r'[0-9a-f]{64}');
final _secretPattern = RegExp(r'[A-Za-z0-9_-]{43}');
final _actorPattern = RegExp(
  r'remote-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
);
final _endpointPattern = RegExp(
  r'https://((?:0|[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]{0,2})){3}):([1-9][0-9]{3,4})',
);

bool _exact(RegExp pattern, Object? value) =>
    value is String && pattern.matchAsPrefix(value)?.end == value.length;

bool _keys(Map<String, dynamic> data, Set<String> keys) =>
    data.length == keys.length && data.keys.every(keys.contains);

bool isRemoteActorId(Object? value) => _exact(_actorPattern, value);

bool _secret(Object? value) {
  if (!_exact(_secretPattern, value)) return false;
  try {
    final s = value as String;
    return base64Url.encode(base64Url.decode('$s=')).replaceAll('=', '') == s;
  } on FormatException {
    return false;
  }
}

bool _positiveTime(Object? value) =>
    value is int && value > 0 && value <= _maxSafeInteger;

Never _invalid() =>
    throw const FormatException('Invalid remote scope or input');

// Fixed, deliberately generic error: never include URL, token, data, or
// platform exception text that could expose a sensitive request.
final class RemoteTransportException implements Exception {
  const RemoteTransportException(this.code);
  final String code;
  @override
  String toString() => 'Remote transport: $code';
}

final class RemoteScope {
  factory RemoteScope.fromJson(
    Map<String, dynamic> value, {
    bool allowTestLoopback = false,
  }) {
    if (!_keys(value, _scopeKeys) ||
        !_exact(_hex, value['tlsFingerprint']) ||
        !_exact(_hex, value['runtimeId']) ||
        !_exact(_hex, value['journalId'])) {
      _invalid();
    }
    final endpoint = value['endpoint'];
    if (endpoint is! String || endpoint.length > 128) _invalid();
    final match = _endpointPattern.matchAsPrefix(endpoint);
    if (match == null || match.end != endpoint.length) _invalid();
    final octets = match.group(1)!.split('.').map(int.parse).toList();
    final port = int.parse(match.group(2)!);
    if (octets.any((n) => n > 255) || port < 1024 || port > 65535) _invalid();
    final a = octets[0], b = octets[1];
    if (!(a == 10 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (allowTestLoopback && match.group(1) == '127.0.0.1'))) {
      _invalid();
    }
    return RemoteScope._(
      endpoint,
      match.group(1)!,
      port,
      value['tlsFingerprint'] as String,
      value['runtimeId'] as String,
      value['journalId'] as String,
    );
  }
  const RemoteScope._(
    this.endpoint,
    this.host,
    this.port,
    this.tlsFingerprint,
    this.runtimeId,
    this.journalId,
  );
  final String endpoint, host, tlsFingerprint, runtimeId, journalId;
  final int port;
  Map<String, dynamic> toJson() => {
    'endpoint': endpoint,
    'tlsFingerprint': tlsFingerprint,
    'runtimeId': runtimeId,
    'journalId': journalId,
  };
  @override
  bool operator ==(Object other) =>
      other is RemoteScope &&
      other.endpoint == endpoint &&
      other.tlsFingerprint == tlsFingerprint &&
      other.runtimeId == runtimeId &&
      other.journalId == journalId;
  @override
  int get hashCode =>
      Object.hash(endpoint, tlsFingerprint, runtimeId, journalId);
}

final class RemoteInvitation {
  factory RemoteInvitation.fromJson(
    Map<String, dynamic> value, {
    bool allowTestLoopback = false,
  }) {
    if (!_keys(value, _invitationKeys) ||
        value['v'] is! int ||
        value['v'] != 1 ||
        !_secret(value['code']) ||
        !_positiveTime(value['expiresAt'])) {
      _invalid();
    }
    final scope = RemoteScope.fromJson({
      for (final key in _scopeKeys) key: value[key],
    }, allowTestLoopback: allowTestLoopback);
    return RemoteInvitation._(
      scope,
      value['code'] as String,
      value['expiresAt'] as int,
    );
  }
  const RemoteInvitation._(this.scope, this.code, this.expiresAt);
  final RemoteScope scope;
  final String code;
  final int expiresAt;
  bool isLiveAt(int now) =>
      now >= 0 && expiresAt > now && expiresAt - now <= 5 * 60 * 1000;
  Map<String, dynamic> toJson() => {
    'v': 1,
    ...scope.toJson(),
    'code': code,
    'expiresAt': expiresAt,
  };
}

final class RemoteResponse {
  const RemoteResponse(this.status, this.body);
  final int status;
  final Map<String, dynamic> body;
}

enum _RemoteRoute { identity, health, pair, approver }

_RemoteRoute? _route(String method, String path) {
  if (method == 'GET' && path == '/api/remote/identity') {
    return _RemoteRoute.identity;
  }
  if (method == 'GET' && path == '/api/health') return _RemoteRoute.health;
  if (method == 'POST' && path == '/api/remote/pair') return _RemoteRoute.pair;
  if (method == 'GET' &&
      _exact(RegExp(r'/api/state(?:\?sessionId=[a-zA-Z0-9-]{1,128})?'), path)) {
    return _RemoteRoute.approver;
  }
  if (method == 'POST' &&
      (path == '/api/recovery/lookup' ||
          _exact(RegExp(r'/api/sessions/[a-zA-Z0-9-]{1,128}/messages'), path) ||
          _exact(
            RegExp(r'/api/actions/[a-zA-Z0-9-]{1,128}/decisions'),
            path,
          ))) {
    return _RemoteRoute.approver;
  }
  return null;
}

/// Single-scope, single-flight. Public TLS-only discovery obtains the exact
/// pinned DER; each subsequent HTTP operation obtains a *new* normally
/// authenticated TLS socket before HttpClient is given access to it.
final class RemoteTransport {
  RemoteTransport._(this.scope, this.timeout);
  final RemoteScope scope;
  final Duration timeout;
  final _tasks = <ConnectionTask<SecureSocket>>{};
  final _sockets = <SecureSocket>{};
  HttpClient? _client;
  SecurityContext? _anchor;
  bool _closed = false, _busy = false, _pairAttempted = false;
  String? _actorId, _boundToken;
  bool _actorVerified = false;
  bool get isClosed => _closed;
  String? get actorId => _actorId;

  static Future<RemoteTransport> open(
    RemoteScope scope, {
    Duration timeout = const Duration(seconds: 7),
  }) async {
    if (timeout <= Duration.zero || timeout > const Duration(seconds: 30)) {
      _invalid();
    }
    final transport = RemoteTransport._(scope, timeout);
    await transport._run(() async {
      // The discovery socket performs only a TLS handshake, no HTTP or
      // credentials. Obtain the pinned certificate as a private trust anchor.
      final discovery = SecurityContext(withTrustedRoots: false)
        ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2;
      final task = await transport._start(discovery, discoveryOnly: true);
      final socket = await task.socket;
      try {
        final certificate = socket.peerCertificate!;
        final anchor = SecurityContext(withTrustedRoots: false)
          ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2
          ..setTrustedCertificatesBytes(
            Platform.isIOS ? certificate.der : utf8.encode(certificate.pem),
          );
        transport._anchor = anchor;
      } finally {
        socket.destroy();
        transport._sockets.remove(socket);
      }
      await transport._identity();
    });
    return transport;
  }

  void _checkOpen() {
    if (_closed) throw const RemoteTransportException('closed');
  }

  bool _certificateMatches(X509Certificate cert) {
    final pin = sha256.convert(cert.der).toString();
    // Both pins are fixed-length lowercase ASCII, compare all bytes.
    var diff = 0;
    for (var i = 0; i < 64; i++) {
      diff |= pin.codeUnitAt(i) ^ scope.tlsFingerprint.codeUnitAt(i);
    }
    final now = DateTime.now();
    return diff == 0 &&
        now.isAfter(cert.startValidity) &&
        now.isBefore(cert.endValidity) &&
        certificateHasIpSan(cert.der, scope.host);
  }

  Future<ConnectionTask<SecureSocket>> _start(
    SecurityContext context, {
    bool discoveryOnly = false,
  }) async {
    _checkOpen();
    final original = await SecureSocket.startConnect(
      scope.host,
      scope.port,
      context: context,
      // Only public certificate discovery. A real HTTP connection never
      // overrides platform trust or hostname/expiry validation.
      onBadCertificate: discoveryOnly
          ? (cert) => !_closed && _certificateMatches(cert)
          : null,
      supportedProtocols: ['http/1.1'],
    );
    if (_closed) {
      original.cancel();
      unawaited(
        original.socket.then<void>(
          (socket) => socket.destroy(),
          onError: (_) {},
        ),
      );
      _checkOpen();
    }
    _tasks.add(original);
    var cancelled = false;
    SecureSocket? connected;
    final verified = original.socket.then(
      (socket) {
        connected = socket;
        _tasks.remove(original);
        final cert = socket.peerCertificate;
        if (_closed ||
            cancelled ||
            cert == null ||
            !_certificateMatches(cert)) {
          socket.destroy();
          throw const RemoteTransportException('certificate_denied');
        }
        _sockets.add(socket);
        return socket;
      },
      onError: (Object error, StackTrace stack) {
        _tasks.remove(original);
        // Report only fixed categories, never raw exception, certificate or path.
        final stage = discoveryOnly ? 'discovery' : 'anchor';
        final details = error is HandshakeException ? error.message : '';
        final category = details.contains('CERTIFICATE_VERIFY_FAILED')
            ? 'verify_denied'
            : 'handshake_denied';
        throw RemoteTransportException('tls_${stage}_$category');
      },
    );
    return ConnectionTask.fromSocket<SecureSocket>(verified, () {
      cancelled = true;
      original.cancel();
      connected?.destroy();
    });
  }

  Future<T> _run<T>(Future<T> Function() operation) async {
    _checkOpen();
    if (_busy) throw const RemoteTransportException('busy');
    _busy = true;
    try {
      return await operation().timeout(
        timeout,
        onTimeout: () {
          close(); // close active HTTP and cancel pending connection tasks
          throw const RemoteTransportException('timeout');
        },
      );
    } on RemoteTransportException {
      close();
      rethrow;
    } catch (_) {
      close();
      throw const RemoteTransportException('connection_denied');
    } finally {
      _busy = false;
    }
  }

  Future<void> _identity() async {
    final response = await _single('GET', '/api/remote/identity');
    if (response.status != 200 ||
        !_keys(response.body, {'runtimeId', 'journalId', 'tlsFingerprint'}) ||
        response.body['runtimeId'] != scope.runtimeId ||
        response.body['journalId'] != scope.journalId ||
        response.body['tlsFingerprint'] != scope.tlsFingerprint) {
      throw const RemoteTransportException('identity_denied');
    }
  }

  Future<RemoteResponse> pair(
    RemoteInvitation invitation, {
    required String name,
  }) async {
    if (invitation.scope != scope ||
        name.isEmpty ||
        name.trim().isEmpty ||
        name.length > 64 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(name) ||
        !invitation.isLiveAt(DateTime.now().millisecondsSinceEpoch)) {
      _invalid();
    }
    return _run(() async {
      if (_pairAttempted || _boundToken != null) {
        throw const RemoteTransportException('pair_already_attempted');
      }
      await _identity();
      if (!invitation.isLiveAt(DateTime.now().millisecondsSinceEpoch)) {
        throw const RemoteTransportException('invitation_expired');
      }
      _pairAttempted = true; // Never retry invitation after lost response.
      final response = await _single(
        'POST',
        '/api/remote/pair',
        payload: _encodePayload({
          'invitation': invitation.toJson(),
          'name': name,
        }),
      );
      if (response.status == 201) {
        final device = response.body['device'];
        if (device is! Map ||
            !isRemoteActorId(device['id']) ||
            device['role'] != 'approver' ||
            !_positiveTime(device['expiresAt']) ||
            (device['expiresAt'] as int) <=
                DateTime.now().millisecondsSinceEpoch ||
            device['revokedAt'] != null ||
            !_secret(response.body['token'])) {
          throw const RemoteTransportException('enrollment_denied');
        }
        _actorId = device['id'] as String;
        _boundToken = response.body['token'] as String;
        _actorVerified = false; // authenticated state is still required
      } else {
        close(); // no auto-retry / silent enrollment
      }
      return response;
    });
  }

  Future<RemoteResponse> request(
    String method,
    String path, {
    Map<String, dynamic>? data,
    String? token,
    String? expectedActorId,
  }) async {
    final route = _route(method, path);
    if (route == null ||
        route == _RemoteRoute.pair ||
        (method == 'GET' && data != null) ||
        (route == _RemoteRoute.approver && !_secret(token)) ||
        (route != _RemoteRoute.approver && token != null) ||
        (method == 'POST' && data == null) ||
        (expectedActorId != null && !isRemoteActorId(expectedActorId))) {
      _invalid();
    }
    // Restored credentials must explicitly identify their previously saved
    // actor to bind on the first state read; pair establishes the same binding
    // only provisionally. No mutation or recovery until state verifies it.
    if (route == _RemoteRoute.approver) {
      if ((_boundToken != null && _boundToken != token) ||
          (_actorId != null &&
              expectedActorId != null &&
              _actorId != expectedActorId) ||
          (_actorId == null && expectedActorId == null) ||
          (method != 'GET' && !_actorVerified)) {
        _invalid();
      }
    }
    // Freeze the payload before the first await. Caller changes must never
    // change a decision or message while the public identity check runs.
    final payload = _encodePayload(data);
    return _run(() async {
      if (route == _RemoteRoute.approver) await _identity();
      if (route == _RemoteRoute.identity) {
        await _identity();
        return RemoteResponse(200, {
          'runtimeId': scope.runtimeId,
          'journalId': scope.journalId,
          'tlsFingerprint': scope.tlsFingerprint,
        });
      }
      final response = await _single(
        method,
        path,
        payload: payload,
        token: token,
      );
      if (route == _RemoteRoute.approver &&
          method == 'GET' &&
          response.status == 200) {
        final device = response.body['device'];
        final expected = expectedActorId ?? _actorId;
        if (device is! Map ||
            !isRemoteActorId(device['id']) ||
            device['role'] != 'approver' ||
            (expected != null && device['id'] != expected)) {
          throw const RemoteTransportException('actor_denied');
        }
        _actorId = device['id'] as String;
        _boundToken = token;
        _actorVerified = true;
      }
      if (route == _RemoteRoute.approver &&
          (response.status == 401 ||
              response.status == 403 ||
              response.status == 409)) {
        close();
      }
      return response;
    });
  }

  List<int>? _encodePayload(Map<String, dynamic>? data) {
    if (data == null) return null;
    try {
      final bytes = utf8.encode(jsonEncode(data));
      if (bytes.length > _maxBytes) _invalid();
      return List<int>.unmodifiable(bytes);
    } catch (_) {
      _invalid(); // Never expose JSON conversion exception contents
    }
  }

  Future<RemoteResponse> _single(
    String method,
    String path, {
    List<int>? payload,
    String? token,
  }) async {
    _checkOpen();
    final anchor = _anchor;
    if (anchor == null || _client != null) {
      throw const RemoteTransportException('unverified_transport');
    }

    final uri = Uri.parse('${scope.endpoint}$path');
    bool used = false;
    final client = HttpClient(context: anchor)
      ..findProxy = ((_) => 'DIRECT')
      ..autoUncompress = false
      ..connectionTimeout = timeout
      ..connectionFactory = (url, proxyHost, proxyPort) async {
        // A fresh transport per request: reject reconnect/retry attempts.
        if (used ||
            proxyHost != null ||
            proxyPort != null ||
            url != uri ||
            url.scheme != 'https' ||
            url.host != scope.host ||
            url.port != scope.port) {
          throw const RemoteTransportException('origin_denied');
        }
        used = true;
        return _start(anchor);
      };
    _client = client;
    try {
      final request = await client.openUrl(method, uri);
      _checkOpen();
      request.followRedirects = false;
      request.persistentConnection = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (token != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        request.headers.set('X-Axis-Journal-Id', scope.journalId);
      }
      if (payload != null) {
        request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        request.contentLength = payload.length;
        request.add(payload);
      }
      final response = await request.close();
      _checkOpen();
      if (response.statusCode >= 300 && response.statusCode < 400) {
        throw const RemoteTransportException('redirect_denied');
      }
      if (response.contentLength > _maxResponse ||
          response.compressionState !=
              HttpClientResponseCompressionState.notCompressed ||
          response.headers.contentType?.mimeType != 'application/json') {
        throw const RemoteTransportException('response_denied');
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        _checkOpen();
        if (bytes.length + chunk.length > _maxResponse) {
          throw const RemoteTransportException('response_denied');
        }
        bytes.add(chunk);
      }
      final decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
      if (decoded is! Map<String, dynamic>) {
        throw const RemoteTransportException('response_denied');
      }
      return RemoteResponse(response.statusCode, decoded);
    } finally {
      client.close(force: true);
      _client = null;
      for (final socket in _sockets) {
        socket.destroy();
      }
      _sockets.clear();
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    // Known production blocker: in Dart 3.14 the public SecureSocket
    // ConnectionTask.cancel() cancels a TCP connect, but does not reliably
    // close a stalled TLS handshake after TCP connected. The deadline still
    // invalidates this instance, prevents any late socket from reaching
    // HttpClient, cancels connection tasks and destroys known active sockets.
    // The peer may retain a stalled pre-HTTP native socket until it closes.
    // An isolate-kill experiment also failed to release that native FD before
    // process exit. Do not wire this module into the production iOS client
    // before a cancellable native transport is implemented and tested.
    _client?.close(force: true);
    for (final task in _tasks) {
      task.cancel();
    }
    _tasks.clear();
    for (final socket in _sockets) {
      socket.destroy();
    }
    _sockets.clear();
    _anchor = null;
    _actorId = null;
    _boundToken = null;
    _actorVerified = false;
  }
}
