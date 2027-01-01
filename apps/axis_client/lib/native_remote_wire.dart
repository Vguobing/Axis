import 'dart:convert';

import 'package:flutter/services.dart';

import 'remote_contract.dart';

/// A raw byte wire. The session owns public-identity and actor authorization;
/// Swift owns peer TLS trust and native cancellation. No app wiring here.
abstract interface class RemoteWire {
  Future<String> open(RemoteScope scope);
  Future<RemoteWireResponse> request({
    required String handle,
    required String method,
    required String path,
    Uint8List? body,
    String? bearer,
    required int timeoutMs,
  });
  Future<void> close(String handle);
}

final class RemoteWireResponse {
  RemoteWireResponse(this.status, Uint8List body)
    : body = Uint8List.fromList(body);
  final int status;
  final Uint8List body;
}

final _handle = RegExp(
  r'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}',
);
final _state = RegExp(r'/api/state(?:\?sessionId=[a-zA-Z0-9-]{1,128})?');
final _history = RegExp(
  r'/api/sessions/[a-zA-Z0-9-]{1,128}/history\?beforeSeq=([1-9][0-9]{0,15})&limit=(?:50|[1-4][0-9]|[1-9])',
);
bool _historyPath(String path) {
  if (path.length > 256) return false;
  final match = _history.matchAsPrefix(path);
  if (match == null || match.end != path.length) return false;
  final cursor = int.tryParse(match.group(1)!);
  return cursor != null && cursor <= 9007199254740991;
}

final _message = RegExp(r'/api/sessions/[a-zA-Z0-9-]{1,128}/messages');
final _decision = RegExp(r'/api/actions/[a-zA-Z0-9-]{1,128}/decisions');
final _token = RegExp(r'[A-Za-z0-9_-]{43}');

bool _exact(RegExp pattern, Object? value) =>
    value is String && pattern.matchAsPrefix(value)?.end == value.length;
bool _secret(Object? value) {
  if (!_exact(_token, value)) return false;
  try {
    final token = value as String;
    return base64Url.encode(base64Url.decode('$token=')).replaceAll('=', '') ==
        token;
  } on FormatException {
    return false;
  }
}

bool _keys(Object? value, Set<String> keys) =>
    value is Map &&
    value.length == keys.length &&
    value.keys.every(keys.contains);
Never _bad() => throw const RemoteTransportException('invalid_input');

const _safeCodes = {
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
};

/// Production channel intentionally disallows loopback even when a scope was
/// parsed by the old isolated Dart fixture with allowTestLoopback.
final class NativeRemoteWire implements RemoteWire {
  const NativeRemoteWire({
    this.channel = const MethodChannel('axis/remote-transport'),
  });
  final MethodChannel channel;

  Future<Object?> _call(String method, Map<String, dynamic> arguments) async {
    try {
      return await channel.invokeMethod<Object?>(method, arguments);
    } on PlatformException catch (error) {
      throw RemoteTransportException(
        _safeCodes.contains(error.code) ? error.code : 'request_denied',
      );
    } catch (_) {
      throw const RemoteTransportException('request_denied');
    }
  }

  @override
  Future<String> open(RemoteScope scope) async {
    try {
      RemoteScope.fromJson(scope.toJson());
    } on FormatException {
      _bad();
    }
    final result = await _call('open', {'scope': scope.toJson()});
    if (!_keys(result, {'handle'}) ||
        !_exact(_handle, (result as Map)['handle'])) {
      // If a malformed channel result still contains a recognizable newly
      // allocated handle, explicitly release it rather than orphan native state.
      if (result is Map && _exact(_handle, result['handle'])) {
        try {
          await close(result['handle'] as String);
        } catch (_) {}
      }
      throw const RemoteTransportException('response_denied');
    }
    return result['handle'] as String;
  }

  @override
  Future<RemoteWireResponse> request({
    required String handle,
    required String method,
    required String path,
    Uint8List? body,
    String? bearer,
    required int timeoutMs,
  }) async {
    final public =
        method == 'GET' &&
        (path == '/api/remote/identity' || path == '/api/health');
    final pair = method == 'POST' && path == '/api/remote/pair';
    final approver =
        (method == 'GET' && (_exact(_state, path) || _historyPath(path))) ||
        (method == 'POST' &&
            (_exact(_message, path) ||
                _exact(_decision, path) ||
                path == '/api/recovery/lookup'));
    if (!_exact(_handle, handle) ||
        !(public || pair || approver) ||
        (approver ? !_secret(bearer) : bearer != null) ||
        (method == 'GET'
            ? body != null
            : body == null || body.lengthInBytes > 16 * 1024 || body.isEmpty) ||
        timeoutMs < 1 ||
        timeoutMs > 30000) {
      _bad();
    }
    final result = await _call('request', {
      'handle': handle,
      'method': method,
      'path': path,
      'body': body == null ? null : Uint8List.fromList(body),
      'bearer': bearer,
      'timeoutMs': timeoutMs,
    });
    if (!_keys(result, {'status', 'body'})) {
      throw const RemoteTransportException('response_denied');
    }
    final map = result as Map;
    final status = map['status'], bytes = map['body'];
    if (status is! int ||
        status < 200 ||
        status > 599 ||
        (status >= 300 && status < 400) ||
        bytes is! Uint8List ||
        bytes.isEmpty ||
        bytes.lengthInBytes > 1024 * 1024) {
      throw const RemoteTransportException('response_denied');
    }
    return RemoteWireResponse(status, bytes);
  }

  @override
  Future<void> close(String handle) async {
    if (!_exact(_handle, handle)) _bad();
    if (await _call('close', {'handle': handle}) != null) {
      throw const RemoteTransportException('response_denied');
    }
  }
}
