import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/local_model_inventory.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

LocalInventoryScope fixtureScope({int port = 40001, String? runtime}) => (
  runtimeId: runtime ?? 'a' * 64,
  instanceId: 'b' * 64,
  port: port,
  journalId: 'c' * 64,
);
Map<String, dynamic> _unknown(List<String> fields) => {
  'status': 'unknown',
  for (final f in fields) f: null,
};
Map<String, dynamic> _metadata() => {
  'account': _unknown(['id', 'loginStatus']),
  'billing': _unknown(['currency', 'cost']),
  'usage': _unknown(['used', 'remaining', 'limit', 'resetAt']),
  'executionStatus': 'not_tested',
  'authorizationStatus': 'not_assessed',
};
Json fixtureReply(
  LocalInventoryScope scope, {
  bool fresh = true,
  int? observedAt,
}) {
  final now = observedAt ?? DateTime.now().millisecondsSinceEpoch;
  return {
    'version': 1,
    'scope': {
      'runtimeId': scope.runtimeId,
      'instanceId': scope.instanceId,
      'port': scope.port,
      'journalId': scope.journalId,
    },
    'inventory': {
      'source': 'ollama_loopback_tags',
      'sourceProfile': 'local-ollama',
      'state': fresh ? 'fresh' : 'unknown',
      'observedAt': fresh ? now : null,
      'lastAttemptAt': fresh ? now : null,
      'refreshing': false,
      'reason': fresh ? null : 'not_observed',
      'models': fresh
          ? [
              for (final name in ['alpha:7b', 'beta:14b', 'tiny:2b'])
                {
                  'canonicalId': name,
                  'modelDigest': 'd' * 64,
                  'sizeBytes': 4000000000,
                  'evidence': 'positive_size_gguf_catalogue_entry',
                  'reportedCapabilities': ['completion'],
                  'reportedContextLength': 4096,
                  'reportedEmbeddingLength': null,
                  'reportedRunner': 'ggml',
                  ..._metadata(),
                },
            ]
          : null,
      'listedRowCount': fresh ? 4 : null,
      'localCandidateCount': fresh ? 3 : null,
      'excludedRowCount': fresh ? 1 : null,
      'catalogueCoverage': fresh ? 'partial_unverified_rows' : null,
      'modelLocality': 'catalogue_evidence_only',
      ..._metadata(),
    },
  };
}

String sign(String token, String data) =>
    Hmac(sha256, utf8.encode(token)).convert(utf8.encode(data)).toString();

class Host {
  Host(this.server) {
    server.listen(handle);
  }
  final HttpServer server;
  final token = base64Url
      .encode(List<int>.generate(32, (i) => i))
      .replaceAll('=', '');
  LocalInventoryScope get scope => fixtureScope(
    port: server.port,
    runtime: sign(token, 'axis/runtime-identity/v1'),
  );
  final calls = <String>[], nonces = <String>{};
  bool advertise = true,
      badScope = false,
      redirect = false,
      changeInstance = false;
  Completer<void>? hold, started;
  Future<void> close() => server.close(force: true);
  Future<AxisApi> connect() async {
    final api = AxisApi('http://127.0.0.1:${server.port}');
    await api.verifyAdminHost(token, await api.health());
    api.setToken(token);
    return api;
  }

  Future<void> handle(HttpRequest req) async {
    try {
      final p = req.uri.path;
      Json data;
      if (p == '/api/health') {
        expect(req.headers.value('authorization'), isNull);
        data = {
          'capabilities': [
            'host-proof-v1',
            'journal-proof-v1',
            if (advertise) 'local-model-inventory-v1',
          ],
        };
      } else if (p == '/api/host/identity') {
        expect(req.headers.value('authorization'), isNull);
        final n = req.uri.queryParameters['challenge']!,
            instance = changeInstance ? 'e' * 64 : scope.instanceId;
        data = {
          'runtimeId': scope.runtimeId,
          'instanceId': instance,
          'port': scope.port,
          'nonce': n,
          'proof': sign(
            token,
            [
              'axis/host-proof/v1',
              scope.runtimeId,
              instance,
              '${scope.port}',
              n,
            ].join('\n'),
          ),
          'journalId': scope.journalId,
          'journalProof': sign(
            token,
            [
              'axis/journal-proof/v1',
              scope.runtimeId,
              instance,
              '${scope.port}',
              n,
              scope.journalId,
            ].join('\n'),
          ),
        };
      } else {
        final action = p.split('/').last;
        calls.add(action);
        expect(p, '/api/host/local-model-inventory/$action');
        expect(['status', 'refresh'], contains(action));
        expect(req.method, 'POST');
        expect(req.headers.value('authorization'), 'Bearer $token');
        expect(req.headers.value('x-axis-journal-id'), scope.journalId);
        expect(req.headers.value('host'), '127.0.0.1:${scope.port}');
        expect(req.headers.value('content-type'), 'application/json');
        expect(req.headers.value('transfer-encoding'), isNull);
        expect(req.contentLength, isPositive);
        final raw = await utf8.decoder.bind(req).join(),
            body = jsonDecode(raw) as Json;
        expect(raw, jsonEncode(body));
        expect(body.keys.toSet(), {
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
        expect(body['runtimeId'], scope.runtimeId);
        expect(body['instanceId'], scope.instanceId);
        expect(body['port'], scope.port);
        expect(body['journalId'], scope.journalId);
        expect(body['action'], action);
        expect(body['params'], action == 'refresh' ? {'confirm': true} : {});
        expect(nonces.add(body['nonce'] as String), isTrue);
        expect(body['nonce'], matches(RegExp(r'^[a-f0-9]{64}$')));
        expect(
          body['proof'],
          sign(
            token,
            jsonEncode([
              'axis/host-local-model-inventory/v1',
              scope.runtimeId,
              scope.instanceId,
              scope.port,
              scope.journalId,
              body['nonce'],
              body['issuedAt'],
              action,
              action == 'refresh' ? [true] : [],
            ]),
          ),
        );
        started?.complete();
        if (hold != null) await hold!.future;
        if (redirect) {
          req.response.statusCode = 302;
          req.response.headers.set('location', '/trap');
        }
        data = fixtureReply(
          badScope ? fixtureScope(port: scope.port) : scope,
          fresh: action == 'refresh',
        );
      }
      req.response.headers.set('content-type', 'application/json');
      req.response.write(jsonEncode(data));
    } finally {
      await req.response.close();
    }
  }
}

void main() {
  test('strict immutable catalogue evidence; reject counts, identity, fake usage and malformed names', () {
    final scope = fixtureScope(), good = fixtureReply(scope);
    final result = LocalModelInventory.parse(good, scope);
    expect(result.models?.length, 3);
    expect(result.excluded, 1);
    expect(
      result.expiredAt(DateTime.now().add(const Duration(seconds: 62))),
      true,
    );
    expect(
      LocalModelInventory.parse(
        fixtureReply(scope, fresh: false),
        scope,
      ).models,
      isNull,
    );
    for (final change in <void Function(Json)>[
      (v) => v['scope']['port'] = 1234,
      (v) => v['inventory']['localCandidateCount'] = 2,
      (v) => v['inventory']['usage']['remaining'] = 100,
      (v) => v['inventory']['models'][0]['canonicalId'] = 'invalid:cloud',
      (v) => v['inventory']['models'][0]['executionStatus'] = 'ready',
      (v) => v['inventory']['extra'] = true,
      (v) => v['inventory']['models'][1]['canonicalId'] = 'alpha:7b',
    ]) {
      final x = fixtureReply(scope);
      change(x);
      expect(() => LocalModelInventory.parse(x, scope), throwsFormatException);
    }
  });
  test('real disposable local fixture canonical proof: explicit refresh only, malformed scope/no redirect', () async {
    final h = Host(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    addTearDown(h.close);
    final api = await h.connect();
    addTearDown(api.close);
    expect(h.calls, isEmpty);
    expect(api.localInventoryScope, h.scope);
    expect((await api.localModelInventoryStatus()).models, isNull);
    expect(h.calls, ['status']);
    expect(
      () => api.refreshLocalModelInventory(confirmed: false),
      throwsA(isA<AxisApiError>()),
    );
    expect(h.calls, ['status']);
    expect(
      (await api.refreshLocalModelInventory(confirmed: true)).models?.length,
      3,
    );
    expect(h.calls, ['status', 'refresh']);
    h.badScope = true;
    await expectLater(
      api.localModelInventoryStatus(),
      throwsA(isA<AxisApiError>()),
    );
    h.badScope = false;
    h.redirect = true;
    await expectLater(
      api.localModelInventoryStatus(),
      throwsA(isA<AxisApiError>()),
    );
    expect(h.calls, ['status', 'refresh', 'status', 'status']);
  });
  test(
    'old/unverified capability or changed host instance cannot dispatch',
    () async {
      final h = Host(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
      addTearDown(h.close);
      h.advertise = false;
      final old = await h.connect();
      addTearDown(old.close);
      await expectLater(
        old.localModelInventoryStatus(),
        throwsA(isA<AxisApiError>()),
      );
      h.advertise = true;
      final api = await h.connect();
      addTearDown(api.close);
      h.changeInstance = true;
      await expectLater(
        api.refreshLocalModelInventory(confirmed: true),
        throwsA(isA<AxisApiError>()),
      );
      expect(h.calls, isEmpty);
    },
  );
  test(
    'single flight and cancelled in-flight response cannot publish',
    () async {
      final h = Host(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
      addTearDown(h.close);
      final api = await h.connect();
      addTearDown(api.close);
      h.hold = Completer();
      h.started = Completer();
      final read = api.localModelInventoryStatus();
      final rejected = expectLater(read, throwsA(isA<AxisApiError>()));
      await h.started!.future;
      await expectLater(
        api.refreshLocalModelInventory(confirmed: true),
        throwsA(isA<AxisApiError>()),
      );
      api.cancelLocalModelInventory();
      h.hold!.complete();
      await rejected;
      expect(h.calls, ['status']);
    },
  );
}
