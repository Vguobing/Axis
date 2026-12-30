import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/remote_device_list_v2.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

const _actor = 'remote-12345678-1234-4123-8123-123456789abc';
String _sign(String token, String message) =>
    Hmac(sha256, utf8.encode(token)).convert(utf8.encode(message)).toString();
Matcher _error(String code) =>
    isA<AxisApiError>().having((e) => e.code, 'code', code);

final class _Host {
  _Host(this.server)
    : token = base64Url
          .encode(List.generate(32, (_) => Random.secure().nextInt(256)))
          .replaceAll('=', '') {
    runtime = _sign(token, 'axis/runtime-identity/v1');
    server.listen(handle);
  }
  final HttpServer server;
  final String token;
  late final String runtime;
  String instance = 'b' * 64, journal = 'c' * 64;
  bool listCap = true,
      v2Cap = true,
      forge = false,
      duplicate = false,
      oversized = false;
  String? redirectPublic;
  int healthReads = 0,
      proofReads = 0,
      listCalls = 0,
      legacyCalls = 0,
      traps = 0,
      anonymousLeaks = 0;
  final nonces = <String>{};
  Object? responseOverride;
  int? responseCode;
  bool redirectAction = false;
  Completer<void>? holdHealth,
      healthStarted,
      holdProof,
      proofStarted,
      holdList,
      listStarted;
  String get endpoint => 'http://127.0.0.1:${server.port}';
  static Future<_Host> open() async =>
      _Host(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
  Future<void> close() => server.close(force: true);
  Future<AxisApi> connect() async {
    final api = AxisApi(endpoint);
    await api.verifyAdminHost(token, await api.health());
    api.setToken(token);
    return api;
  }

  void reply(HttpRequest request, int code, Object data) {
    request.response.statusCode = code;
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode(data));
  }

  Json get payload {
    final now = DateTime.now().millisecondsSinceEpoch;
    return {
      'pairingVersion': 2,
      'runtimeId': runtime,
      'journalId': journal,
      'observedAt': now,
      'devices': [
        {
          'id': _actor,
          'name': 'iPhone 15 Pro Max',
          'role': 'approver',
          'enrollmentVersion': 2,
          'createdAt': now - 86400000,
          'credentialIssuedAt': now - 42,
          'expiresAt': now - 42 + 86400000,
          'revokedAt': null,
          'authorizationState': 'active',
        },
      ],
    };
  }

  Future<void> handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (path == '/trap') {
        traps++;
        reply(request, 200, {});
        return;
      }
      if (path == '/api/health' || path == '/api/host/identity') {
        if (request.headers.value('authorization') != null ||
            request.headers.value('x-axis-journal-id') != null) {
          anonymousLeaks++;
          reply(request, 403, {});
          return;
        }
        if (redirectPublic == path) {
          request.response.statusCode = 307;
          request.response.headers.set('location', '/trap');
          return;
        }
        if (path == '/api/health') {
          healthReads++;
          healthStarted?.complete();
          if (holdHealth != null) await holdHealth!.future;
          if (oversized) {
            reply(request, 200, {'pad': 'x' * 16385});
            return;
          }
          final caps = [
            'host-proof-v1',
            'journal-proof-v1',
            'remote-control-v1',
            if (v2Cap) 'remote-control-v2',
            if (listCap) 'remote-device-list-v2',
            if (duplicate) 'remote-device-list-v2',
          ];
          reply(request, 200, {
            'ok': true,
            'protocol': 1,
            'host': '127.0.0.1',
            'capabilities': caps,
          });
          return;
        }
        proofReads++;
        proofStarted?.complete();
        if (holdProof != null) await holdProof!.future;
        final nonce = request.uri.queryParameters['challenge']!;
        reply(request, 200, {
          'runtimeId': runtime,
          'instanceId': instance,
          'port': server.port,
          'journalId': journal,
          'nonce': nonce,
          'proof': forge
              ? 'f' * 64
              : _sign(
                  token,
                  [
                    'axis/host-proof/v1',
                    runtime,
                    instance,
                    '${server.port}',
                    nonce,
                  ].join('\n'),
                ),
          'journalProof': _sign(
            token,
            [
              'axis/journal-proof/v1',
              runtime,
              instance,
              '${server.port}',
              nonce,
              journal,
            ].join('\n'),
          ),
        });
        return;
      }
      expect(request.headers.value('authorization'), 'Bearer $token');
      expect(request.headers.value('x-axis-journal-id'), journal);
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
      expect(data['runtimeId'], runtime);
      expect(data['instanceId'], instance);
      expect(data['port'], server.port);
      expect(data['journalId'], journal);
      expect(nonces.add(data['nonce'] as String), isTrue);
      if (path == '/api/host/remote/status') {
        legacyCalls++;
        expect(data['params'], {});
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
              'status',
              [],
            ]),
          ),
        );
        reply(request, 200, {
          'status': {'state': 'closed', 'reason': 'not_started'},
        });
        return;
      }
      expect(path, '/api/host/remote/devices-v2');
      listCalls++;
      expect(request.method, 'POST');
      expect(request.uri.hasQuery, isFalse);
      expect(request.headers.value('content-type'), 'application/json');
      expect(data['action'], 'devices-v2');
      expect(data['params'], {'pairingVersion': 2});
      expect(data['issuedAt'], isA<int>());
      expect(
        (DateTime.now().millisecondsSinceEpoch - (data['issuedAt'] as int))
            .abs(),
        lessThan(30000),
      );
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
            'devices-v2',
            [2],
          ]),
        ),
      );
      listStarted?.complete();
      if (holdList != null) await holdList!.future;
      if (redirectAction) {
        request.response.statusCode = 307;
        request.response.headers.set('location', '/trap');
        return;
      }
      reply(request, responseCode ?? 200, responseOverride ?? payload);
    } catch (_) {
      // Never print fixture request/bearer on assertion failures.
      try {
        reply(request, 500, {
          'error': 'fixture_failure',
          'message': 'fixture failure',
        });
      } catch (_) {}
    } finally {
      try {
        await request.response.close();
      } catch (_) {}
    }
  }
}

void main() {
  test('live transport obtains fresh anonymous actual capability and both proofs; typed read only, V1 status unchanged', () async {
    final h = await _Host.open();
    addTearDown(h.close);
    final api = await h.connect();
    addTearDown(api.close);
    expect(h.healthReads, 1);
    expect(h.proofReads, 1);
    for (var i = 0; i < 2; i++) {
      final data = await api.remoteDeviceAuthorizationsV2();
      expect(
        data.devices.single.lifecycle,
        RemoteAuthorizationLifecycle.active,
      );
      expect(
        data.devices.single.createdAt,
        lessThan(data.devices.single.credentialIssuedAt),
      );
    }
    expect(h.healthReads, 3);
    expect(h.proofReads, 3);
    expect(h.listCalls, 2);
    expect(h.anonymousLeaks, 0);
    expect(h.nonces.length, 2);
    expect((await api.remoteStatus())['state'], 'closed');
    expect(h.legacyCalls, 1);
  });
  test('unverified host and changed/missing V2 capability, instance, journal or forged proof never send bearer action', () async {
    final h = await _Host.open();
    addTearDown(h.close);
    final unverified = AxisApi(h.endpoint);
    addTearDown(unverified.close);
    unverified.setToken(h.token);
    await expectLater(
      unverified.remoteDeviceAuthorizationsV2(),
      throwsA(_error('remote_unverified')),
    );
    expect(h.healthReads, 0);
    final api = await h.connect();
    addTearDown(api.close);
    h.listCap = false;
    await expectLater(
      api.remoteDeviceAuthorizationsV2(),
      throwsA(_error('remote_unverified')),
    );
    h.listCap = true;
    h.v2Cap = false;
    await expectLater(
      api.remoteDeviceAuthorizationsV2(),
      throwsA(_error('remote_unverified')),
    );
    h.v2Cap = true;
    h.duplicate = true;
    await expectLater(
      api.remoteDeviceAuthorizationsV2(),
      throwsA(_error('remote_unverified')),
    );
    h.duplicate = false;
    h.instance = 'd' * 64;
    await expectLater(
      api.remoteDeviceAuthorizationsV2(),
      throwsA(_error('remote_unverified')),
    );
    h.instance = 'b' * 64;
    h.journal = 'e' * 64;
    await expectLater(
      api.remoteDeviceAuthorizationsV2(),
      throwsA(_error('remote_unverified')),
    );
    h.journal = 'c' * 64;
    h.forge = true;
    await expectLater(
      api.remoteDeviceAuthorizationsV2(),
      throwsA(_error('remote_unverified')),
    );
    expect(h.listCalls, 0);
    expect(h.anonymousLeaks, 0);
    h.forge = false;
    expect(
      await api.remoteDeviceAuthorizationsV2(),
      isA<RemoteDeviceAuthorizationListV2>(),
    );
  });
  test('public oversized and redirects fail before bearer; action redirect/malformed/404 never fallback or retry', () async {
    final h = await _Host.open();
    addTearDown(h.close);
    final api = await h.connect();
    addTearDown(api.close);
    for (final path in ['/api/health', '/api/host/identity']) {
      h.redirectPublic = path;
      await expectLater(
        api.remoteDeviceAuthorizationsV2(),
        throwsA(_error('remote_response_denied')),
      );
    }
    h.redirectPublic = null;
    h.oversized = true;
    await expectLater(
      api.remoteDeviceAuthorizationsV2(),
      throwsA(_error('remote_response_denied')),
    );
    expect(h.listCalls, 0);
    expect(h.traps, 0);
    h.oversized = false;
    h.redirectAction = true;
    await expectLater(
      api.remoteDeviceAuthorizationsV2(),
      throwsA(_error('remote_outcome_unknown')),
    );
    expect(h.listCalls, 1);
    expect(h.traps, 0);
    h.redirectAction = false;
    h.responseOverride = {'devices': []};
    await expectLater(
      api.remoteDeviceAuthorizationsV2(),
      throwsA(_error('remote_outcome_unknown')),
    );
    expect(h.listCalls, 2);
    h.responseCode = 404;
    h.responseOverride = {'error': 'not_found', 'message': h.token};
    await expectLater(
      api.remoteDeviceAuthorizationsV2(),
      throwsA(_error('remote_unsupported')),
    );
    expect(api.remoteControlSupported, isTrue);
    h.responseCode = 409;
    h.responseOverride = {
      'error': 'remote_device_list_unavailable',
      'message': h.token,
    };
    try {
      await api.remoteDeviceAuthorizationsV2();
      fail('expected rejection');
    } catch (e) {
      expect(e, _error('remote_device_list_unavailable'));
      expect(e.toString(), isNot(contains(h.token)));
    }
    expect(h.listCalls, 4);
    expect(h.legacyCalls, 0);
    h.responseCode = null;
    h.responseOverride = null;
    expect((await api.remoteStatus())['state'], 'closed');
    expect(h.legacyCalls, 1);
  });
  test(
    'same flight as V1 admin and closing during anonymous proof stops send',
    () async {
      final h = await _Host.open();
      addTearDown(h.close);
      final api = await h.connect();
      addTearDown(api.close);
      h.holdProof = Completer<void>();
      h.proofStarted = Completer<void>();
      final pending = api.remoteDeviceAuthorizationsV2();
      final result = expectLater(pending, throwsA(isA<AxisApiError>()));
      await h.proofStarted!.future;
      await expectLater(api.remoteStatus(), throwsA(_error('remote_busy')));
      await expectLater(
        api.remoteDeviceAuthorizationsV2(),
        throwsA(_error('remote_busy')),
      );
      api.close();
      h.holdProof!.complete();
      await result;
      expect(h.listCalls, 0);
      expect(h.legacyCalls, 0);
    },
  );
}
