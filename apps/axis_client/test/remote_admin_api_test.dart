import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:axis_client/axis_api.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

const _caps = <String, dynamic>{
  'capabilities': ['host-proof-v1', 'journal-proof-v1', 'remote-control-v1'],
};
const _deviceId = 'remote-01234567-89ab-4cde-8fab-0123456789ab';
String _token() => base64Url
    .encode(List.generate(32, (_) => Random.secure().nextInt(256)))
    .replaceAll('=', '');
String _sign(String token, String text) =>
    Hmac(sha256, utf8.encode(token)).convert(utf8.encode(text)).toString();
Matcher _error(String code) =>
    isA<AxisApiError>().having((e) => e.code, 'fixed code', code);

/// Real disposable HTTP socket, independent verifier for the documented V1
/// HMAC array and exact headers. Never starts a real private-LAN listener.
final class _Host {
  _Host(this.server) : token = _token() {
    runtime = _sign(token, 'axis/runtime-identity/v1');
    server.listen(_handle);
  }
  final HttpServer server;
  final String token;
  late final String runtime;
  String instance = 'a' * 64, journal = 'b' * 64;
  bool badProof = false, closed = false, advertisesRemote = true;
  int proofs = 0, traps = 0;
  final actions = <Json>[], nonces = <String>{};
  Json? Function(String action, Json params)? custom;
  String? redirect;
  int? rejectStatus;
  String? rejectCode;
  final _devices = <Json>[];
  late Json active;
  Json status = {'state': 'closed', 'reason': 'not_started'};
  Completer<void>? holdProof;
  Completer<void>? proofStarted;
  String get endpoint => 'http://127.0.0.1:${server.port}';
  Json get remoteScope => {
    'endpoint': 'https://192.168.42.5:8789',
    'tlsFingerprint': 'c' * 64,
    'runtimeId': runtime,
    'journalId': journal,
  };
  Json get device => {
    'id': _deviceId,
    'name': 'Synthetic phone',
    'role': 'approver',
    'createdAt': 1000000,
    'expiresAt': 87400000,
    'revokedAt': null,
  };
  static Future<_Host> open() async =>
      _Host(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
  Future<AxisApi> connect() async {
    final api = AxisApi(endpoint);
    await api.verifyAdminHost(token, await api.health());
    api.setToken(token);
    return api;
  }

  Future<void> close() => server.close(force: true);
  void _reply(HttpRequest request, int code, Json data) {
    request.response.statusCode = code;
    request.response.headers.set('content-type', 'application/json');
    request.response.write(jsonEncode(data));
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      if (request.uri.path == '/trap') {
        traps++;
        _reply(request, 200, {});
        return;
      }
      if (request.uri.path == '/api/health') {
        expect(request.headers.value('authorization'), isNull);
        _reply(request, 200, {
          'capabilities': advertisesRemote
              ? _caps['capabilities']
              : ['host-proof-v1', 'journal-proof-v1'],
        });
        return;
      }
      if (request.uri.path == '/api/host/identity') {
        proofs++;
        expect(request.headers.value('authorization'), isNull);
        final nonce = request.uri.queryParameters['challenge']!;
        expect(nonce, hasLength(64));
        proofStarted?.complete();
        if (holdProof != null) await holdProof!.future;
        final currentInstance = instance,
            currentJournal = journal,
            port = server.port;
        _reply(request, 200, {
          'runtimeId': runtime,
          'instanceId': currentInstance,
          'port': port,
          'nonce': nonce,
          'proof': badProof
              ? 'f' * 64
              : _sign(
                  token,
                  [
                    'axis/host-proof/v1',
                    runtime,
                    currentInstance,
                    port.toString(),
                    nonce,
                  ].join('\n'),
                ),
          'journalId': currentJournal,
          'journalProof': _sign(
            token,
            [
              'axis/journal-proof/v1',
              runtime,
              currentInstance,
              port.toString(),
              nonce,
              currentJournal,
            ].join('\n'),
          ),
        });
        return;
      }
      expect(request.headers.value('authorization'), 'Bearer $token');
      expect(request.headers.value('x-axis-journal-id'), journal);
      expect(request.headers.value('host'), '127.0.0.1:${server.port}');
      if (request.uri.path == '/api/devices') {
        expect(request.method, 'GET');
        _reply(request, 200, {
          'devices': _devices.isEmpty
              ? [
                  {...device, 'id': '11234567-89ab-4cde-8fab-0123456789ab'},
                  device,
                ]
              : _devices,
        });
        return;
      }
      expect(request.method, 'POST');
      expect(request.headers.value('content-type'), 'application/json');
      expect(request.uri.hasQuery, isFalse);
      final raw = await utf8.decoder.bind(request).join();
      final data = jsonDecode(raw) as Json;
      expect(jsonEncode(data), raw);
      expect(data.keys.toSet(), {
        'runtimeId',
        'instanceId',
        'port',
        'journalId',
        'nonce',
        'issuedAt',
        'action',
        'params',
        'proof',
      });
      final action = request.uri.path.split('/').last,
          params = data['params'] as Json;
      expect(request.uri.path, '/api/host/remote/$action');
      expect(data['action'], action);
      expect(data['runtimeId'], runtime);
      expect(data['instanceId'], instance);
      expect(data['port'], server.port);
      expect(data['journalId'], journal);
      expect(data['issuedAt'], isA<int>());
      expect(
        (DateTime.now().millisecondsSinceEpoch - data['issuedAt'] as int).abs(),
        lessThan(30000),
      );
      expect(data['nonce'], matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(nonces.add(data['nonce'] as String), isTrue);
      final binding = switch (action) {
        'status' || 'interfaces' => <Object?>[],
        'start' => [
          params['interfaceName'],
          params['address'],
          params['port'],
          true,
        ],
        'revoke' => [params['deviceId'], true],
        _ => [true],
      };
      expect(params, switch (action) {
        'status' || 'interfaces' => <String, dynamic>{},
        'start' => {
          'interfaceName': 'enTest',
          'address': '192.168.42.5',
          'port': 8789,
          'confirm': true,
        },
        'revoke' => {'deviceId': _deviceId, 'confirm': true},
        _ => {'confirm': true},
      });
      expect(
        data['proof'],
        _sign(
          token,
          jsonEncode([
            'axis/host-remote-control/v1',
            runtime,
            instance,
            server.port,
            journal,
            data['nonce'],
            data['issuedAt'],
            action,
            binding,
          ]),
        ),
      );
      actions.add(data);
      if (redirect != null) {
        request.response.statusCode = 307;
        request.response.headers.set('location', redirect!);
        return;
      }
      if (rejectStatus != null) {
        _reply(request, rejectStatus!, {
          'error': rejectCode ?? token,
          'message': token,
        });
        return;
      }
      final customReply = custom?.call(action, params);
      if (customReply != null) {
        _reply(request, 200, customReply);
        return;
      }
      switch (action) {
        case 'status':
          _reply(request, 200, {'status': status});
          break;
        case 'interfaces':
          _reply(request, 200, {
            'interfaces': [
              {'interfaceName': 'enTest', 'address': '192.168.42.5'},
            ],
          });
          break;
        case 'start':
          status = {
            'state': 'active',
            'interfaceName': 'enTest',
            'address': '192.168.42.5',
            'port': 8789,
            'scope': remoteScope,
          };
          _reply(request, 200, {'status': status});
          break;
        case 'stop':
          status = {'state': 'closed', 'reason': 'stopped'};
          _reply(request, 200, {'status': status});
          break;
        case 'invite':
          _reply(request, 200, {
            'invitation': {
              'v': 1,
              ...remoteScope,
              'code': _token(),
              'expiresAt': DateTime.now().millisecondsSinceEpoch + 300000,
            },
          });
          break;
        case 'revoke':
          _reply(request, 200, {
            'device': {...device, 'revokedAt': 2000000},
          });
          break;
        default:
          _reply(request, 404, {'error': 'not_found', 'message': 'Unknown'});
      }
    } catch (error) {
      // Never print synthetic fixture credential or payload from assertion.
      if (error is TestFailure) {
        _reply(request, 500, {
          'error': 'fixture_assertion',
          'message': 'Fixture validation failed',
        });
      } else if (!closed) {
        try {
          _reply(request, 500, {
            'error': 'fixture_failure',
            'message': 'Fixture failure',
          });
        } catch (_) {}
      }
    } finally {
      try {
        await request.response.close();
      } catch (_) {}
    }
  }
}

void main() {
  test('all remote administration controls use exact fresh identity, action HMAC and strict reply shapes', () async {
    final host = await _Host.open();
    addTearDown(host.close);
    final api = await host.connect();
    addTearDown(api.close);
    expect(api.remoteAvailable, isTrue);
    expect((await api.remoteStatus())['state'], 'closed');
    expect(await api.remoteInterfaces(), [
      {'interfaceName': 'enTest', 'address': '192.168.42.5'},
    ]);
    final started = await api.remoteStart(
      interfaceName: 'enTest',
      address: '192.168.42.5',
      port: 8789,
      confirm: true,
    );
    expect(started['state'], 'active');
    expect(started['scope'], host.remoteScope);
    final invitation = await api.remoteInvite(confirm: true);
    expect(invitation['runtimeId'], host.runtime);
    expect(invitation['code'], isA<String>());
    expect((await api.remoteDevices()).map((x) => x['id']), [_deviceId]);
    expect(
      (await api.remoteRevoke(deviceId: _deviceId, confirm: true))['revokedAt'],
      2000000,
    );
    expect((await api.remoteStop(confirm: true))['state'], 'closed');
    expect(host.actions.map((x) => x['action']), [
      'status',
      'interfaces',
      'start',
      'invite',
      'revoke',
      'stop',
    ]);
    expect(host.nonces.length, 6);
    expect(host.proofs, 8);
  });
  test(
    'unverified or false consent/invalid selection never sends proof or action',
    () async {
      final host = await _Host.open();
      addTearDown(host.close);
      final raw = AxisApi(host.endpoint);
      addTearDown(raw.close);
      raw.setToken(host.token);
      await expectLater(
        raw.remoteStatus(),
        throwsA(_error('remote_unverified')),
      );
      expect(host.proofs, 0);
      expect(host.actions, isEmpty);
      final api = await host.connect();
      addTearDown(api.close);
      final before = host.proofs;
      for (final bad in [
        () => api.remoteStart(
          interfaceName: 'enTest',
          address: '192.168.42.5',
          port: 8789,
          confirm: false,
        ),
        () => api.remoteStart(
          interfaceName: 'en Test',
          address: '192.168.42.5',
          port: 8789,
          confirm: true,
        ),
        () => api.remoteStart(
          interfaceName: 'enTest',
          address: '192.168.042.5',
          port: 8789,
          confirm: true,
        ),
        () => api.remoteStart(
          interfaceName: 'enTest',
          address: '127.0.0.1',
          port: 8789,
          confirm: true,
        ),
        () => api.remoteStart(
          interfaceName: 'enTest',
          address: '192.168.42.5',
          port: 443,
          confirm: true,
        ),
        () => api.remoteInvite(confirm: false),
        () => api.remoteStop(confirm: false),
        () => api.remoteRevoke(deviceId: 'host-admin', confirm: true),
      ]) {
        expect(bad, throwsA(_error('remote_invalid_input')));
      }
      expect(host.proofs, before);
      expect(host.actions, isEmpty);
    },
  );
  test('verified actual capability gates old hosts; ordinary reproof retains same-instance marker', () async {
    final host = await _Host.open();
    addTearDown(host.close);
    host.advertisesRemote = false;
    final api = await host.connect();
    addTearDown(api.close);
    expect(api.remoteAvailable, isTrue);
    expect(api.remoteControlSupported, isFalse);
    final before = host.proofs;
    await expectLater(
      api.remoteStatus(),
      throwsA(_error('remote_unsupported')),
    );
    expect(host.proofs, before);
    expect(host.actions, isEmpty);
    await api.devices();
    expect(api.remoteControlSupported, isFalse);
    await expectLater(
      api.remoteInvite(confirm: true),
      throwsA(_error('remote_unsupported')),
    );
    expect(host.actions, isEmpty);
    host.advertisesRemote = true;
    await api.verifyAdminHost(host.token, await api.health());
    expect(api.remoteControlSupported, isTrue);
    await api.devices();
    expect(api.remoteControlSupported, isTrue);
    expect((await api.remoteStatus())['state'], 'closed');
    host.instance = 'd' * 64;
    await api.devices();
    expect(api.remoteControlSupported, isFalse);
    await expectLater(
      api.remoteStatus(),
      throwsA(_error('remote_instance_changed')),
    );
    expect(host.actions.length, 1);
  });
  test('actual advertised route missing maps unsupported; revoke missing target remains rejection', () async {
    final host = await _Host.open();
    addTearDown(host.close);
    final api = await host.connect();
    addTearDown(api.close);
    host.rejectStatus = 404;
    host.rejectCode = 'not_found';
    await expectLater(
      api.remoteRevoke(deviceId: _deviceId, confirm: true),
      throwsA(_error('not_found')),
    );
    expect(api.remoteControlSupported, isTrue);
    await expectLater(
      api.remoteStatus(),
      throwsA(_error('remote_unsupported')),
    );
    expect(api.remoteControlSupported, isFalse);
    final before = host.actions.length;
    await expectLater(
      api.remoteStatus(),
      throwsA(_error('remote_unsupported')),
    );
    expect(host.actions.length, before);
  });
  test(
    'changed instance or journal, bad proof prevents remote bearer/action',
    () async {
      final host = await _Host.open();
      addTearDown(host.close);
      final api = await host.connect();
      addTearDown(api.close);
      host.instance = 'd' * 64;
      await expectLater(
        api.remoteInvite(confirm: true),
        throwsA(_error('remote_instance_changed')),
      );
      expect(host.actions, isEmpty);
      expect(api.remoteControlSupported, isFalse);
      final before = host.proofs;
      await expectLater(
        api.remoteStatus(),
        throwsA(_error('remote_instance_changed')),
      );
      expect(host.proofs, before);
      await api.verifyAdminHost(host.token, await api.health());
      expect(api.remoteControlSupported, isTrue);
      expect((await api.remoteStatus())['state'], 'closed');
      expect(host.actions.length, 1);
      host.journal = 'e' * 64;
      await expectLater(
        api.remoteStop(confirm: true),
        throwsA(_error('journal_mismatch')),
      );
      expect(host.actions.length, 1);
      host.journal = 'b' * 64;
      host.badProof = true;
      await expectLater(api.remoteStatus(), throwsA(_error('unverified_host')));
      expect(host.actions.length, 1);
    },
  );
  test('redirect and malformed or lost action reply remain unknown, no follow/retry/secret error', () async {
    final host = await _Host.open();
    addTearDown(host.close);
    final api = await host.connect();
    addTearDown(api.close);
    host.redirect = '/trap';
    await expectLater(
      api.remoteInvite(confirm: true),
      throwsA(_error('remote_outcome_unknown')),
    );
    expect(host.traps, 0);
    expect(host.actions.length, 1);
    host.redirect = null;
    host.custom = (action, _) => {
      'invitation': {
        'v': 1,
        ...host.remoteScope,
        'code': _token(),
        'expiresAt': 1,
      },
    };
    await expectLater(
      api.remoteInvite(confirm: true),
      throwsA(_error('remote_outcome_unknown')),
    );
    expect(host.actions.length, 2);
    host.custom = null;
    host.rejectStatus = 500;
    try {
      await api.remoteStop(confirm: true);
      fail('expected unknown');
    } catch (error) {
      expect(
        error,
        isA<AxisApiError>().having(
          (e) => e.code,
          'code',
          'remote_outcome_unknown',
        ),
      );
      expect(error.toString(), isNot(contains(host.token)));
    }
    expect(host.actions.length, 3);
    host.rejectStatus = 403;
    try {
      await api.remoteStop(confirm: true);
      fail('expected denial');
    } catch (error) {
      expect(
        error,
        isA<AxisApiError>().having((e) => e.code, 'code', 'remote_rejected'),
      );
      expect(error.toString(), isNot(contains(host.token)));
    }
  });
  test('malformed active scope and duplicate interface/address or remote device shape fail closed', () async {
    final host = await _Host.open();
    addTearDown(host.close);
    final api = await host.connect();
    addTearDown(api.close);
    host.custom = (action, _) => {
      'status': {
        'state': 'active',
        'interfaceName': 'enTest',
        'address': '192.168.42.5',
        'port': 8789,
        'scope': {...host.remoteScope, 'journalId': 'f' * 64},
      },
    };
    await expectLater(
      api.remoteStatus(),
      throwsA(_error('remote_outcome_unknown')),
    );
    host.custom = (action, _) => {
      'interfaces': [
        {'interfaceName': 'enTest', 'address': '192.168.42.5'},
        {'interfaceName': 'enOther', 'address': '192.168.42.5'},
      ],
    };
    await expectLater(
      api.remoteInterfaces(),
      throwsA(_error('remote_outcome_unknown')),
    );
    host.custom = null;
    host._devices.add({...host.device, 'id': 'remote-INVALID'});
    await expectLater(
      api.remoteDevices(),
      throwsA(_error('remote_outcome_unknown')),
    );
  });
  test('single admin action flight and close during delayed public proof do not dispatch', () async {
    final host = await _Host.open();
    addTearDown(host.close);
    final api = await host.connect();
    addTearDown(api.close);
    host.holdProof = Completer<void>();
    host.proofStarted = Completer<void>();
    final pending = api.remoteInvite(confirm: true);
    final failure = expectLater(pending, throwsA(isA<AxisApiError>()));
    await host.proofStarted!.future;
    await expectLater(api.remoteStatus(), throwsA(_error('remote_busy')));
    api.close();
    host.holdProof!.complete();
    await failure;
    expect(host.actions, isEmpty);
    expect(api.remoteAvailable, isFalse);
  });
}
