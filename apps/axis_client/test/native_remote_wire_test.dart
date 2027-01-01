import 'dart:convert';

import 'package:axis_client/native_remote_wire.dart';
import 'package:axis_client/remote_contract.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const handle = '01234567-89ab-4cde-8fab-0123456789ab';
final scope = RemoteScope.fromJson({
  'endpoint': 'https://192.168.20.9:8789',
  'runtimeId': 'a' * 64,
  'journalId': 'b' * 64,
  'tlsFingerprint': 'c' * 64,
});
final token = base64Url.encode(List<int>.filled(32, 31)).replaceAll('=', '');
final bytes = Uint8List.fromList(
  utf8.encode('{"requestId":"synthetic","body":"sample"}'),
);

Matcher fixed(String code) => isA<RemoteTransportException>().having(
  (e) => e.code,
  'fixed error category',
  code,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('axis/test-native-remote-wire');
  const wire = NativeRemoteWire(channel: channel);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<MethodCall> calls;
  late Object? Function(MethodCall) handler;
  setUp(() {
    calls = [];
    handler = (call) => switch (call.method) {
      'open' => {'handle': handle},
      'request' => {
        'status': 200,
        'body': Uint8List.fromList([123, 125]),
      },
      'close' => null,
      _ => throw StateError('unexpected synthetic method'),
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return handler(call);
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('open, request typed data and nullable fields, close use exact native contract', () async {
    expect(await wire.open(scope), handle);
    final public = await wire.request(
      handle: handle,
      method: 'GET',
      path: '/api/remote/identity',
      timeoutMs: 1200,
    );
    expect(public.status, 200);
    expect(public.body, [123, 125]);
    await wire.request(
      handle: handle,
      method: 'POST',
      path: '/api/sessions/session-one/messages',
      body: bytes,
      bearer: token,
      timeoutMs: 1200,
    );
    await wire.close(handle);
    expect(calls.map((call) => call.method), [
      'open',
      'request',
      'request',
      'close',
    ]);
    expect(calls[0].arguments, {'scope': scope.toJson()});
    expect(calls[1].arguments, {
      'handle': handle,
      'method': 'GET',
      'path': '/api/remote/identity',
      'body': null,
      'bearer': null,
      'timeoutMs': 1200,
    });
    expect(calls[2].arguments, {
      'handle': handle,
      'method': 'POST',
      'path': '/api/sessions/session-one/messages',
      'body': bytes,
      'bearer': token,
      'timeoutMs': 1200,
    });
    expect((calls[2].arguments as Map)['body'], isA<Uint8List>());
    expect(calls[3].arguments, {'handle': handle});
  });

  test(
    'open reply must be exact map with canonical lowercase opaque handle',
    () async {
      for (final invalid in [
        null,
        handle,
        {'handle': handle.toUpperCase()},
        {'handle': 'a' * 64},
        {'handle': '$handle\n'},
        {'handle': handle, 'extra': true},
        {'handle': 5},
      ]) {
        handler = (_) => invalid;
        await expectLater(wire.open(scope), throwsA(fixed('response_denied')));
      }
    },
  );

  test('request reply enforces integer status and Uint8List, exact fields and response cap', () async {
    for (final invalid in [
      null,
      {
        'status': '200',
        'body': Uint8List.fromList([123, 125]),
      },
      {
        'status': 200.0,
        'body': Uint8List.fromList([123, 125]),
      },
      {
        'status': 307,
        'body': Uint8List.fromList([123, 125]),
      },
      {
        'status': 600,
        'body': Uint8List.fromList([123, 125]),
      },
      {
        'status': 200,
        'body': [123, 125],
      },
      {'status': 200, 'body': '{}'},
      {'status': 200, 'body': Uint8List(0)},
      {'status': 200, 'body': Uint8List(1024 * 1024 + 1)},
      {
        'status': 200,
        'body': Uint8List.fromList([123, 125]),
        'extra': true,
      },
    ]) {
      handler = (_) => invalid;
      await expectLater(
        wire.request(
          handle: handle,
          method: 'GET',
          path: '/api/remote/identity',
          timeoutMs: 1000,
        ),
        throwsA(fixed('response_denied')),
      );
    }
  });

  test('invalid outbound handle, timeout and oversized input never leave Dart via MethodChannel', () async {
    for (final bad in ['bad', handle.toUpperCase(), '$handle\n', 'a' * 64]) {
      await expectLater(
        wire.request(
          handle: bad,
          method: 'GET',
          path: '/api/remote/identity',
          timeoutMs: 1000,
        ),
        throwsA(fixed('invalid_input')),
      );
      await expectLater(wire.close(bad), throwsA(fixed('invalid_input')));
    }
    for (final timeout in [0, -1, 30001]) {
      await expectLater(
        wire.request(
          handle: handle,
          method: 'GET',
          path: '/api/remote/identity',
          timeoutMs: timeout,
        ),
        throwsA(fixed('invalid_input')),
      );
    }
    await expectLater(
      wire.request(
        handle: handle,
        method: 'POST',
        path: '/api/sessions/session-one/messages',
        body: Uint8List(16 * 1024 + 1),
        bearer: token,
        timeoutMs: 1000,
      ),
      throwsA(fixed('invalid_input')),
    );
    expect(calls, isEmpty);
  });

  test(
    'close requires null acknowledgement and stale native errors remain fixed',
    () async {
      handler = (_) => true;
      await expectLater(wire.close(handle), throwsA(fixed('response_denied')));
      handler = (_) => throw PlatformException(
        code: 'stale_handle',
        message: 'do not echo synthetic token',
        details: token,
      );
      await expectLater(wire.close(handle), throwsA(fixed('stale_handle')));
    },
  );

  test('native error codes are allowlisted and secret-bearing raw details are never exposed', () async {
    for (final code in [
      'trust_denied',
      'closed',
      'deadline',
      'network_denied',
      'request_denied',
      'redirect_denied',
      'unknown-$token',
    ]) {
      handler = (_) => throw PlatformException(
        code: code,
        message: 'secret $token',
        details: {'raw': token},
      );
      try {
        await wire.request(
          handle: handle,
          method: 'GET',
          path: '/api/remote/identity',
          timeoutMs: 1000,
        );
        fail('expected fixed rejection');
      } on RemoteTransportException catch (error) {
        expect(
          error.code,
          code.startsWith('unknown-') ? 'request_denied' : code,
        );
        expect(error.toString(), isNot(contains(token)));
        expect(error.toString(), isNot(contains('secret')));
      }
    }
  });

  test('test-loopback scope is refused before platform channel', () async {
    final loopback = RemoteScope.fromJson({
      ...scope.toJson(),
      'endpoint': 'https://127.0.0.1:8789',
    }, allowTestLoopback: true);
    await expectLater(wire.open(loopback), throwsA(fixed('invalid_input')));
    expect(calls, isEmpty);
  });
  test('malformed newly allocated valid handle is explicitly closed', () async {
    handler = (call) =>
        call.method == 'open' ? {'handle': handle, 'extra': true} : null;
    await expectLater(wire.open(scope), throwsA(fixed('response_denied')));
    expect(calls.map((c) => c.method), ['open', 'close']);
    expect(calls.last.arguments, {'handle': handle});
  });

  test('native wire itself denies admin, ambiguous routes, invalid bearer and unexpected bodies', () async {
    for (final call
        in <({String method, String path, Uint8List? body, String? bearer})>[
          (method: 'POST', path: '/api/host/stop', body: bytes, bearer: token),
          (
            method: 'GET',
            path: 'https://192.168.20.9:8789/api/state',
            body: null,
            bearer: token,
          ),
          (
            method: 'GET',
            path: '/api/state?sessionId=x&other=y',
            body: null,
            bearer: token,
          ),
          (method: 'GET', path: '/api/state', body: null, bearer: 'invalid'),
          (
            method: 'GET',
            path: '/api/remote/identity',
            body: null,
            bearer: token,
          ),
          (
            method: 'POST',
            path: '/api/remote/pair',
            body: bytes,
            bearer: token,
          ),
          (
            method: 'GET',
            path: '/api/remote/identity',
            body: bytes,
            bearer: null,
          ),
          (
            method: 'POST',
            path: '/api/sessions/session-one/messages',
            body: null,
            bearer: token,
          ),
        ]) {
      await expectLater(
        wire.request(
          handle: handle,
          method: call.method,
          path: call.path,
          body: call.body,
          bearer: call.bearer,
          timeoutMs: 1000,
        ),
        throwsA(fixed('invalid_input')),
      );
    }
    expect(calls, isEmpty);
  });

  test('history wire accepts only canonical bounded authenticated GET', () async {
    const first = '/api/sessions/a/history?beforeSeq=1&limit=1';
    final last =
        '/api/sessions/${'a' * 128}/history?beforeSeq=9007199254740991&limit=50';
    final valid = [
      first,
      last,
      for (var limit = 1; limit <= 50; limit++)
        '/api/sessions/a/history?beforeSeq=1&limit=$limit',
    ];
    for (final path in valid) {
      expect(
        (await wire.request(
          handle: handle,
          method: 'GET',
          path: path,
          bearer: token,
          timeoutMs: 1000,
        )).status,
        200,
      );
      expect(calls.last.arguments, {
        'handle': handle,
        'method': 'GET',
        'path': path,
        'body': null,
        'bearer': token,
        'timeoutMs': 1000,
      });
    }
    final badPaths = [
      '/api/sessions/a/history',
      '/api/sessions/a/history?limit=1&beforeSeq=1',
      '/api/sessions/a/history?beforeSeq=0&limit=1',
      '/api/sessions/a/history?beforeSeq=01&limit=1',
      '/api/sessions/a/history?beforeSeq=9007199254740992&limit=1',
      '/api/sessions/a/history?beforeSeq=999999999999999999999&limit=1',
      '/api/sessions/a/history?beforeSeq=-1&limit=1',
      '/api/sessions/a/history?beforeSeq=1.0&limit=1',
      '/api/sessions/a/history?beforeSeq=1e1&limit=1',
      '/api/sessions/a/history?beforeSeq=%31&limit=1',
      '/api/sessions/a/history?beforeSeq=1&limit=0',
      '/api/sessions/a/history?beforeSeq=1&limit=01',
      '/api/sessions/a/history?beforeSeq=1&limit=51',
      '$first&limit=2',
      '$first&beforeSeq=2',
      '$first#x',
      '$first\n',
      '/api/sessions/%61/history?beforeSeq=1&limit=1',
      '/api/sessions/a_a/history?beforeSeq=1&limit=1',
      '/api/sessions//history?beforeSeq=1&limit=1',
      '/api/sessions/${'a' * 129}/history?beforeSeq=1&limit=1',
    ];
    for (final path in badPaths) {
      await expectLater(
        wire.request(
          handle: handle,
          method: 'GET',
          path: path,
          bearer: token,
          timeoutMs: 1000,
        ),
        throwsA(fixed('invalid_input')),
      );
    }
    for (final bearer in [null, 'invalid']) {
      await expectLater(
        wire.request(
          handle: handle,
          method: 'GET',
          path: first,
          bearer: bearer,
          timeoutMs: 1000,
        ),
        throwsA(fixed('invalid_input')),
      );
    }
    await expectLater(
      wire.request(
        handle: handle,
        method: 'GET',
        path: first,
        bearer: token,
        body: bytes,
        timeoutMs: 1000,
      ),
      throwsA(fixed('invalid_input')),
    );
    await expectLater(
      wire.request(
        handle: handle,
        method: 'POST',
        path: first,
        bearer: token,
        body: bytes,
        timeoutMs: 1000,
      ),
      throwsA(fixed('invalid_input')),
    );
    expect(
      calls.length,
      valid.length,
    ); // only valid inputs reached the channel.
  });
}
