import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:axis_client/provider_account_api.dart'
    show ProviderFixtureScope;
import 'package:axis_client/provider_account_recovery_api.dart';
import 'package:axis_client/provider_account_recovery_outbox.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

String id(int n) => '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
int now() => DateTime.now().millisecondsSinceEpoch;
RecoveryStableScope stable(ProviderFixtureScope s) =>
    (runtimeId: s.runtimeId, journalId: s.journalId);
RecoveryJson scopeJson(ProviderFixtureScope s) => {
  'runtimeId': s.runtimeId,
  'instanceId': s.instanceId,
  'port': s.port,
  'journalId': s.journalId,
};
ProviderRecoveryEntry begin(ProviderFixtureScope s, int n) =>
    ProviderRecoveryEntry.create(
      stable(s),
      ProviderRecoveryOperation.addBegin,
      {'provider': 'deepseek', 'intentId': id(n)},
      createdAt: now(),
    );
ProviderRecoveryEntry binding(
  ProviderFixtureScope s,
  ProviderRecoveryReceipt a,
  int n, {
  int? authorizationExpiresAt,
}) => ProviderRecoveryEntry.create(
  stable(s),
  ProviderRecoveryOperation.bindingComplete,
  {
    'accountRef': a.accountRef,
    'expectedEpoch': a.credentialEpoch,
    'attemptId': a.attemptId,
    'authorizationExpiresAt': authorizationExpiresAt ?? now() + 600000,
    'intentId': id(n),
  },
  createdAt: now(),
);
ProviderRecoveryEntry selection(
  ProviderFixtureScope s,
  ProviderRecoveryReceipt a,
  ProviderRecoveryOperation op,
  int n,
) => ProviderRecoveryEntry.create(stable(s), op, {
  'accountRef': a.accountRef,
  'expectedEpoch': a.credentialEpoch,
  'intentId': id(n),
}, createdAt: now());

class LineChild {
  final Process p;
  final StreamIterator<String> lines;
  bool stopped = false;
  LineChild(this.p, this.lines);
  static Future<LineChild> start(String script) async {
    final p = await Process.start('node', [script]);
    p.stderr.drain<void>();
    return LineChild(
      p,
      StreamIterator(
        p.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      ),
    );
  }

  Future<RecoveryJson> next() async {
    if (!await lines.moveNext().timeout(const Duration(seconds: 20))) {
      throw StateError('fixture closed');
    }
    return jsonDecode(lines.current) as RecoveryJson;
  }

  Future<void> send(Object value) async {
    p.stdin.writeln(value is String ? value : jsonEncode(value));
    await p.stdin.flush();
  }

  Future<RecoveryJson> ask(Object value) async {
    await send(value);
    return next();
  }

  Future<void> kill() async {
    if (stopped) return;
    stopped = true;
    p.kill(ProcessSignal.sigkill);
    await p.exitCode.timeout(const Duration(seconds: 15));
    await lines.cancel();
  }

  Future<void> stop() async {
    if (stopped) return;
    stopped = true;
    await send('stop');
    await p.stdin.close();
    expect(await p.exitCode.timeout(const Duration(seconds: 15)), 0);
    await lines.cancel();
  }
}

class HostFixture {
  final LineChild child;
  final ProviderFixtureScope scope;
  final String token;
  final RecoveryJson witness;
  HostFixture(this.child, this.scope, this.token, this.witness);
  static Future<HostFixture> start(String root, {RecoveryJson? witness}) async {
    final p = await LineChild.start(
      '../../tests/provider_account_recovery_http_child.mjs',
    );
    try {
      final v = await p.ask({
        'root': root,
        'mode': witness == null ? 'create' : 'open',
        'witness': ?witness,
      });
      if (v['type'] != 'ready') throw StateError('fixture unavailable');
      final w = v['witness'] as RecoveryJson;
      final raw = HttpClient();
      final response = await (await raw.getUrl(
        Uri.parse(
          'http://127.0.0.1:${v['port']}/api/host/identity?challenge=${'a' * 64}',
        ),
      )).close();
      final proof = jsonDecode(
        await response.transform(utf8.decoder).join(),
      ) as RecoveryJson;
      raw.close(force: true);
      final scope = (
        runtimeId: w['runtimeId'] as String,
        instanceId: proof['instanceId'] as String,
        port: v['port'] as int,
        journalId: w['journalId'] as String,
      );
      return HostFixture(p, scope, v['token'], w);
    } catch (_) {
      await p.kill();
      rethrow;
    }
  }

  Future<void> approve(ProviderRecoveryEntry entry, {String? pause}) async {
    expect(
      (await child.ask({
        'type': 'approve',
        'scope': scopeJson(scope),
        'action': entry.operation.action,
        'params': entry.mutationParams,
        'pause': ?pause,
      }))['type'],
      'approved',
    );
  }

  Future<RecoveryJson> counts() => child.ask('counts');
  ProviderAccountRecoveryFixtureApi api(ProviderRecoveryOutboxStore store) =>
      ProviderAccountRecoveryFixtureApi(
        scope: scope,
        fixtureAdminToken: token,
        outbox: store,
      );
}

class DurableOutbox implements ProviderRecoveryOutboxStore {
  final LineChild child;
  final RecoveryJson witness;
  DurableOutbox(this.child, this.witness);
  static Future<DurableOutbox> start(
    String root, {
    RecoveryJson? witness,
  }) async {
    final p = await LineChild.start(
      '../../tests/provider_recovery_client_outbox_fixture.mjs',
    );
    try {
      final v = await p.ask({
        'root': root,
        'mode': witness == null ? 'create' : 'open',
        'witness': ?witness,
      });
      if (v['type'] != 'ready') throw StateError('outbox absent');
      return DurableOutbox(p, v['witness']);
    } catch (_) {
      await p.kill();
      rethrow;
    }
  }

  @override
  Future<List<ProviderRecoveryEntry>> pending() async {
    final response = await child.ask({'type': 'pending'});
    if (response['type'] != 'pending' || response['entries'] is! List) {
      throw StateError('outbox unavailable');
    }
    return List<ProviderRecoveryEntry>.unmodifiable(
      (response['entries'] as List).map((e) => ProviderRecoveryEntry.decode(e)),
    );
  }

  @override
  Future<void> put(ProviderRecoveryEntry e) async {
    if ((await child.ask({'type': 'put', 'entry': e.encode()}))['type'] !=
        'put') {
      throw StateError('outbox denied');
    }
  }

  @override
  Future<void> terminalize(
    ProviderRecoveryEntry e,
    ProviderRecoveryDisposition d,
  ) async {
    if ((await child.ask({
          'type': 'terminalize',
          'entry': e.encode(),
          'disposition': d.name,
        }))['type'] !=
        'terminalized') {
      throw StateError('outbox denied');
    }
  }
}

Future<String> temp(String prefix) async {
  final d = await Directory.systemTemp.createTemp(prefix);
  addTearDown(() => d.delete(recursive: true));
  return d.resolveSymbolicLinks();
}

Future<ProviderRecoveryReceipt> doMutation(
  HostFixture host,
  ProviderAccountRecoveryFixtureApi api,
  ProviderRecoveryEntry e,
) async {
  await host.approve(e);
  final result = await api.submit(e, scopeCurrent: () => true, confirmed: true);
  expect(result.state, ProviderRecoverySubmissionState.responseReceived);
  expect((await api.pending()).single.encode(), e.encode());
  final proof = await api.recover(e, scopeCurrent: () => true);
  expect(proof.disposition, ProviderRecoveryDisposition.confirmed);
  expect(proof.historical, true);
  expect(await api.pending(), isEmpty);
  expect(proof.receipt!.accountRef, result.receipt!.accountRef);
  return proof.receipt!;
}

class MemoryOutbox implements ProviderRecoveryOutboxStore {
  final List<ProviderRecoveryEntry> rows = [];
  int puts = 0, terminal = 0;
  bool failPut = false, failTerminal = false;
  @override
  Future<List<ProviderRecoveryEntry>> pending() async =>
      List.unmodifiable(rows);
  @override
  Future<void> put(ProviderRecoveryEntry e) async {
    puts++;
    if (failPut || rows.isNotEmpty) throw StateError('denied');
    rows.add(e);
  }

  @override
  Future<void> terminalize(
    ProviderRecoveryEntry e,
    ProviderRecoveryDisposition d,
  ) async {
    terminal++;
    if (failTerminal) throw StateError('denied');
    rows.removeWhere((x) => x.encode() == e.encode());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  test('strict immutable recovery metadata and exact historical receipt; no private data or unknown-as-rejection', () {
    final s = (
          runtimeId: 'a' * 64,
          instanceId: 'b' * 64,
          port: 12345,
          journalId: 'c' * 64,
        ),
        e = begin(s, 1);
    expect(ProviderRecoveryEntry.decode(e.encode()).digest, e.digest);
    for (final line in [
      e.encode().replaceFirst('{"version":2', '{"version":2,"version":2'),
      e.encode().replaceFirst('"digest":', '"credentialRef":"fake","digest":'),
      e.encode().replaceFirst('deepseek', 'other'),
      e.encode().replaceFirst(e.digest, 'd' * 64),
    ]) {
      expect(() => ProviderRecoveryEntry.decode(line), throwsFormatException);
    }
    final at = now(),
        receipt = {
          'kind': 'attempt',
          'attemptId': id(99),
          'accountRef': 'account-${id(98)}',
          'credentialEpoch': 1,
          'mode': 'add',
          'state': 'pending',
          'createdAt': at,
          'expiresAt': at + 300000,
        };
    final result = {
      'disposition': 'confirmed',
      'historical': true,
      'committedAt': at,
      'receipt': receipt,
    };
    expect(
      ProviderRecoveryResult.parse(result, e, now: at).disposition,
      ProviderRecoveryDisposition.confirmed,
    );
    for (final bad in [
      {...result, 'historical': false},
      {
        ...result,
        'receipt': {...receipt, 'nativeRef': 'fake'},
      },
      {
        ...result,
        'receipt': {...receipt, 'credentialEpoch': 2},
      },
      {...result, 'committedAt': at + 1},
      {'disposition': 'unknown', 'receipt': receipt},
      {
        'disposition': 'rejected',
        'historical': true,
        'rejectedAt': at,
        'reason': 'generic_http_error',
      },
    ]) {
      expect(
        () => ProviderRecoveryResult.parse(bad, e, now: at),
        throwsFormatException,
      );
    }
    expect(
      ProviderRecoveryResult.parse(
        {'disposition': 'unknown'},
        e,
        now: at,
      ).historical,
      false,
    );
  });
  test('actual durable outbox before host dispatch; successful reply/status never reconciles; durable rejected clears exact intent', () async {
    final root = await temp('axis-provider-account-recovery-http-fixture-'),
        out = await temp('axis-provider-recovery-client-outbox-');
    final h = await HostFixture.start(root);
    addTearDown(h.child.kill);
    final store = await DurableOutbox.start(out);
    addTearDown(store.child.kill);
    final api = h.api(store);
    addTearDown(api.close);
    final e = begin(h.scope, 1);
    await h.approve(e);
    expect(
      (await api.submit(e, scopeCurrent: () => true, confirmed: true)).state,
      ProviderRecoverySubmissionState.responseReceived,
    );
    expect((await store.pending()).single.encode(), e.encode());
    expect(await api.status(scopeCurrent: () => true), isEmpty);
    expect((await store.pending()).single.encode(), e.encode());
    expect(
      (await api.submit(
        begin(h.scope, 2),
        scopeCurrent: () => true,
        confirmed: true,
      )).state,
      ProviderRecoverySubmissionState.notSubmitted,
    );
    final receipt = (await api.recover(e, scopeCurrent: () => true)).receipt!;
    expect(await store.pending(), isEmpty);
    expect(
      (await api.submit(e, scopeCurrent: () => true, confirmed: true)).state,
      ProviderRecoverySubmissionState.notSubmitted,
    );
    final a = await doMutation(h, api, binding(h.scope, receipt, 3));
    final r = await doMutation(
      h,
      api,
      selection(h.scope, a, ProviderRecoveryOperation.revoke, 4),
    );
    expect(r.state, 'revoked');
    final rejected = selection(
      h.scope,
      a,
      ProviderRecoveryOperation.disable,
      5,
    );
    await h.approve(rejected);
    expect(
      (await api.submit(
        rejected,
        scopeCurrent: () => true,
        confirmed: true,
      )).state,
      ProviderRecoverySubmissionState.unconfirmed,
    );
    expect((await store.pending()).single.encode(), rejected.encode());
    final proof = await api.recover(rejected, scopeCurrent: () => true);
    expect(proof.disposition, ProviderRecoveryDisposition.rejected);
    expect(await store.pending(), isEmpty);
    expect(
      (await api.submit(
        rejected,
        scopeCurrent: () => true,
        confirmed: true,
      )).state,
      ProviderRecoverySubmissionState.notSubmitted,
    );
    expect(await h.counts(), {
      'type': 'counts',
      'nativeCalls': 1,
      'launches': 0,
    });
    await store.child.stop();
    await h.child.stop();
  });
  test('actual host and independent client outbox restart: lost commit resolves by lookup only; lost claim remains unknown/no replay', () async {
    final root = await temp('axis-provider-account-recovery-http-fixture-'),
        out = await temp('axis-provider-recovery-client-outbox-');
    var h = await HostFixture.start(root);
    addTearDown(h.child.kill);
    final hostWitness = h.witness, old = h.scope;
    var store = await DurableOutbox.start(out);
    addTearDown(store.child.kill);
    final outWitness = store.witness;
    var api = h.api(store);
    addTearDown(api.close);
    final a = await doMutation(h, api, begin(h.scope, 10));
    final e = binding(h.scope, a, 11);
    await h.approve(e, pause: 'committed');
    final future = api.submit(e, scopeCurrent: () => true, confirmed: true);
    expect((await h.child.next())['type'], 'committed');
    // Directly observed durable client intent while HTTP response has not completed.
    expect((await store.pending()).single.encode(), e.encode());
    await h.child.kill();
    expect((await future).state, ProviderRecoverySubmissionState.unconfirmed);
    await store.child.kill();
    api.close();
    h = await HostFixture.start(root, witness: hostWitness);
    addTearDown(h.child.kill);
    store = await DurableOutbox.start(out, witness: outWitness);
    addTearDown(store.child.kill);
    api = h.api(store);
    addTearDown(api.close);
    expect(stable(h.scope), stable(old));
    expect(h.scope.instanceId, isNot(old.instanceId));
    expect(h.scope.port, isNot(old.port));
    final restored = (await api.pending()).single;
    expect(restored.encode(), e.encode());
    expect(
      (await api.status(scopeCurrent: () => true)).single.state,
      'enabled',
    );
    expect((await api.pending()).single.encode(), e.encode());
    final resolved = await api.recover(restored, scopeCurrent: () => true);
    expect(resolved.disposition, ProviderRecoveryDisposition.confirmed);
    expect(resolved.receipt!.state, 'enabled');
    expect(await api.pending(), isEmpty);
    expect(await h.counts(), {
      'type': 'counts',
      'nativeCalls': 0,
      'launches': 0,
    });
    // A committed terminal tombstone remains after independent outbox crash.
    await store.child.kill();
    api.close();
    store = await DurableOutbox.start(out, witness: outWitness);
    addTearDown(store.child.kill);
    api = h.api(store);
    addTearDown(api.close);
    expect(await api.pending(), isEmpty);
    expect(
      (await api.submit(
        restored,
        scopeCurrent: () => true,
        confirmed: true,
      )).state,
      ProviderRecoverySubmissionState.notSubmitted,
    );
    final b = await doMutation(h, api, begin(h.scope, 12));
    final unknown = binding(
      h.scope,
      b,
      13,
      authorizationExpiresAt: now() + 1500,
    );
    await h.approve(unknown, pause: 'claim');
    final pendingSubmit = api.submit(
      unknown,
      scopeCurrent: () => true,
      confirmed: true,
    );
    expect((await h.child.next())['type'], 'claim');
    expect((await store.pending()).single.encode(), unknown.encode());
    await h.child.kill();
    expect(
      (await pendingSubmit).state,
      ProviderRecoverySubmissionState.unconfirmed,
    );
    await store.child.kill();
    api.close();
    h = await HostFixture.start(root, witness: hostWitness);
    addTearDown(h.child.kill);
    store = await DurableOutbox.start(out, witness: outWitness);
    addTearDown(store.child.kill);
    api = h.api(store);
    addTearDown(api.close);
    final expiry = unknown.binding['authorizationExpiresAt'] as int;
    if (now() <= expiry) {
      await Future<void>.delayed(Duration(milliseconds: expiry - now() + 20));
    }
    expect(now() > expiry, true);
    final outstanding = (await api.pending()).single;
    expect(outstanding.encode(), unknown.encode());
    expect(
      (await api.recover(outstanding, scopeCurrent: () => true)).disposition,
      ProviderRecoveryDisposition.unknown,
    );
    expect((await api.pending()).single.encode(), unknown.encode());
    expect((await api.status(scopeCurrent: () => true)).length, 1);
    expect((await api.pending()).single.encode(), unknown.encode());
    expect(
      (await api.submit(
        outstanding,
        scopeCurrent: () => true,
        confirmed: true,
      )).state,
      ProviderRecoverySubmissionState.notSubmitted,
    );
    expect(
      (await api.submit(
        binding(h.scope, b, 14),
        scopeCurrent: () => true,
        confirmed: true,
      )).state,
      ProviderRecoverySubmissionState.notSubmitted,
    );
    expect(await h.counts(), {
      'type': 'counts',
      'nativeCalls': 0,
      'launches': 0,
    });
    // Inspect only the independent synthetic client store after normal close;
    // no host admin token or provider/private reference is ever persisted.
    await store.child.stop();
    final dbBytes = await File('$out/outbox.sqlite').readAsBytes();
    final raw = latin1.decode(dbBytes);
    expect(raw, contains(unknown.intentId));
    for (final forbidden in [
      h.token,
      'nativecred-',
      'credentialRef',
      'apiKey',
      'balance',
      'synthetic-ipc-fixture-key',
    ]) {
      expect(raw, isNot(contains(forbidden)));
    }
    await h.child.stop();
  }, timeout: const Timeout(Duration(minutes: 2)));
  test('failed durable put => zero bearer; failed terminal write leaves pending; fake wrong journal denies bearer', () async {
    final token = base64Url.encode(List<int>.filled(32, 7)).replaceAll('=', '');
    String mac(String t) =>
        Hmac(sha256, utf8.encode(token)).convert(utf8.encode(t)).toString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final s = (
      runtimeId: mac('axis/runtime-identity/v1'),
      instanceId: 'd' * 64,
      port: server.port,
      journalId: 'e' * 64,
    );
    final calls = <String>[], auth = <String?>[];
    bool wrong = true, dropProof = false, malformed = false;
    server.listen((req) async {
      calls.add(req.uri.path);
      auth.add(req.headers.value('authorization'));
      final res = req.response;
      res.headers.contentType = ContentType.json;
      res.headers.set('cache-control', 'no-store');
      Object body;
      if (req.uri.path == '/api/health') {
        body = {
          'ok': true,
          'protocol': 1,
          'mode': 'local-demo-marker',
          'host': '127.0.0.1',
          'capabilities': [
            'host-proof-v1',
            'journal-proof-v1',
            providerRecoveryCapability,
          ],
        };
      } else if (req.uri.path == '/api/host/identity') {
        final nonce = req.uri.queryParameters['challenge']!,
            j = wrong ? 'f' * 64 : s.journalId,
            parts = [s.runtimeId, s.instanceId, s.port.toString(), nonce];
        body = {
          'runtimeId': s.runtimeId,
          'instanceId': s.instanceId,
          'port': s.port,
          'nonce': nonce,
          'journalId': j,
          'proof': mac(['axis/host-proof/v1', ...parts].join('\n')),
          'journalProof': mac(
            ['axis/journal-proof/v1', ...parts, j].join('\n'),
          ),
        };
        if (dropProof) {
          final socket = await res.detachSocket(writeHeaders: false);
          final raw = utf8.encode(jsonEncode(body));
          socket.add(
            ascii.encode(
              'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nContent-Length: ${raw.length}\r\nConnection: keep-alive\r\n\r\n',
            ),
          );
          socket.add(raw);
          await socket.flush();
          await socket.close();
          socket.destroy();
          return;
        }
      } else {
        await req.drain<void>();
        final at = now();
        body = {
          'version': 2,
          'source': 'disposable_provider_account_recovery_fixture',
          'synthetic': true,
          'scope': scopeJson(s),
          'value': {
            'disposition': 'confirmed',
            'historical': true,
            if (malformed) 'credentialRef': 'nativecred-fake',
            'committedAt': at,
            'receipt': {
              'kind': 'attempt',
              'attemptId': id(99),
              'accountRef': 'account-${id(98)}',
              'credentialEpoch': 1,
              'mode': 'add',
              'state': 'pending',
              'createdAt': at,
              'expiresAt': at + 300000,
            },
          },
        };
      }
      res.write(jsonEncode(body));
      await res.close();
    });
    final store = MemoryOutbox()..failPut = true;
    final api = ProviderAccountRecoveryFixtureApi(
      scope: s,
      fixtureAdminToken: token,
      outbox: store,
    );
    addTearDown(api.close);
    final e = begin(s, 20);
    expect(
      (await api.submit(e, scopeCurrent: () => true, confirmed: true)).state,
      ProviderRecoverySubmissionState.notSubmitted,
    );
    expect(calls, isEmpty);
    store.failPut = false;
    expect(
      (await api.submit(e, scopeCurrent: () => true, confirmed: true)).state,
      ProviderRecoverySubmissionState.unconfirmed,
    );
    expect(calls, ['/api/health', '/api/host/identity']);
    expect(auth, [null, null]);
    expect(store.rows.single.encode(), e.encode());
    wrong = false;
    dropProof = true;
    final count = calls.length;
    expect(
      (await api.recover(e, scopeCurrent: () => true)).disposition,
      ProviderRecoveryDisposition.unknown,
    );
    expect(calls.skip(count), ['/api/health', '/api/host/identity']);
    expect(auth.skip(count), [null, null]);
    expect(store.rows.single.encode(), e.encode());
    dropProof = false;
    malformed = true;
    expect(
      (await api.recover(e, scopeCurrent: () => true)).disposition,
      ProviderRecoveryDisposition.unknown,
    );
    expect(store.terminal, 0);
    expect(store.rows.single.encode(), e.encode());
    malformed = false;
    store.failTerminal = true;
    expect(
      (await api.recover(e, scopeCurrent: () => true)).disposition,
      ProviderRecoveryDisposition.unknown,
    );
    expect(store.rows.single.encode(), e.encode());
    expect(store.terminal, 1);
    expect(calls.last, '/api/host/provider-account-recovery-v2/lookup');
    store.failTerminal = false;
    expect(
      (await api.recover(e, scopeCurrent: () => true)).disposition,
      ProviderRecoveryDisposition.confirmed,
    );
    expect(store.rows, isEmpty);
  });
  test('durable outbox witness and expired/mismatched historical binding receipts stay unknown across reopen', () async {
    final root = await temp('axis-provider-recovery-client-outbox-');
    final token = base64Url.encode(List<int>.filled(32, 9)).replaceAll('=', '');
    String mac(String value) =>
        Hmac(sha256, utf8.encode(token)).convert(utf8.encode(value)).toString();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final scope = (
      runtimeId: mac('axis/runtime-identity/v1'),
      instanceId: 'd' * 64,
      port: server.port,
      journalId: 'c' * 64,
    );
    final old = now() - 10000,
        entry = ProviderRecoveryEntry.create(
          stable(scope),
          ProviderRecoveryOperation.bindingComplete,
          {
            'accountRef': 'account-${id(70)}',
            'expectedEpoch': 2,
            'attemptId': id(71),
            'authorizationExpiresAt': old + 1000,
            'intentId': id(72),
          },
          createdAt: old,
        );
    var store = await DurableOutbox.start(root);
    addTearDown(store.child.kill);
    await store.put(entry);
    final witness = store.witness;
    await store.child.kill();
    await expectLater(
      DurableOutbox.start(
        root,
        witness: {
          ...witness,
          'file': {'dev': '0', 'ino': '0'},
        },
      ),
      throwsA(isA<StateError>()),
    );
    store = await DurableOutbox.start(root, witness: witness);
    addTearDown(store.child.kill);
    var variant = 0;
    final requests = <String>[];
    server.listen((req) async {
      requests.add(req.uri.path);
      final res = req.response;
      res.headers.contentType = ContentType.json;
      res.headers.set('cache-control', 'no-store');
      Object value;
      if (req.uri.path == '/api/health') {
        value = {
          'ok': true,
          'protocol': 1,
          'mode': 'local-demo-marker',
          'host': '127.0.0.1',
          'capabilities': [
            'host-proof-v1',
            'journal-proof-v1',
            providerRecoveryCapability,
          ],
        };
      } else if (req.uri.path == '/api/host/identity') {
        final nonce = req.uri.queryParameters['challenge']!,
            parts = [
              scope.runtimeId,
              scope.instanceId,
              scope.port.toString(),
              nonce,
            ];
        value = {
          'runtimeId': scope.runtimeId,
          'instanceId': scope.instanceId,
          'port': scope.port,
          'nonce': nonce,
          'journalId': scope.journalId,
          'proof': mac(['axis/host-proof/v1', ...parts].join('\n')),
          'journalProof': mac(
            ['axis/journal-proof/v1', ...parts, scope.journalId].join('\n'),
          ),
        };
      } else {
        await req.drain<void>();
        final committed = variant == 0 ? now() : old + 500;
        final receipt = {
          'kind': 'account',
          'accountRef': variant == 1
              ? 'account-${id(99)}'
              : entry.binding['accountRef'],
          'credentialEpoch': variant == 2 ? 3 : 2,
          'state': 'enabled',
          'createdAt': old,
          'updatedAt': committed,
        };
        value = {
          'version': 2,
          'source': 'disposable_provider_account_recovery_fixture',
          'synthetic': true,
          'scope': scopeJson(scope),
          'value': {
            'disposition': 'confirmed',
            'historical': true,
            'committedAt': committed,
            'receipt': receipt,
            if (variant == 3) 'credentialRef': 'nativecred-private',
          },
        };
      }
      res.write(jsonEncode(value));
      await res.close();
    });
    var api = ProviderAccountRecoveryFixtureApi(
      scope: scope,
      fixtureAdminToken: token,
      outbox: store,
    );
    addTearDown(api.close);
    for (variant = 0; variant < 4; variant++) {
      final restored = (await api.pending()).single;
      expect(restored.encode(), entry.encode());
      expect(
        (await api.recover(restored, scopeCurrent: () => true)).disposition,
        ProviderRecoveryDisposition.unknown,
      );
      expect((await api.pending()).single.encode(), entry.encode());
    }
    // A new store process/client still sees the exact unresolved entry, not
    // the fake current account state or any malformed terminal result.
    api.close();
    await store.child.kill();
    store = await DurableOutbox.start(root, witness: witness);
    addTearDown(store.child.kill);
    api = ProviderAccountRecoveryFixtureApi(
      scope: scope,
      fixtureAdminToken: token,
      outbox: store,
    );
    addTearDown(api.close);
    expect((await api.pending()).single.encode(), entry.encode());
    expect(
      (await api.submit(
        entry,
        scopeCurrent: () => true,
        confirmed: true,
      )).state,
      ProviderRecoverySubmissionState.notSubmitted,
    );
    expect(
      requests
          .where((p) => p.startsWith('/api/host/provider-account-recovery-v2/'))
          .toList(),
      List.filled(4, '/api/host/provider-account-recovery-v2/lookup'),
    );
    await store.child.stop();
  });
}
