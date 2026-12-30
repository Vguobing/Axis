import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:axis_client/provider_account_api.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime.now().millisecondsSinceEpoch;
String id(int n) => '00000000-0000-4000-8000-${n.toString().padLeft(12, '0')}';
final _token = base64Url.encode(List<int>.filled(32, 7)).replaceAll('=', '');
String mac(String message) =>
    Hmac(sha256, utf8.encode(_token)).convert(utf8.encode(message)).toString();
ProviderFixtureScope scope(int port) => (
  runtimeId: mac('axis/runtime-identity/v1'),
  instanceId: 'a' * 64,
  port: port,
  journalId: 'b' * 64,
);
Map<String, dynamic> scopeJson(ProviderFixtureScope s) => {
  'runtimeId': s.runtimeId,
  'instanceId': s.instanceId,
  'port': s.port,
  'journalId': s.journalId,
};
Map<String, dynamic> envelope(ProviderFixtureScope s, Object value) => {
  'version': 1,
  'source': 'disposable_provider_account_fixture',
  'synthetic': true,
  'scope': scopeJson(s),
  'value': value,
};
Map<String, dynamic> attempt({int n = 1}) => {
  'attemptId': id(n),
  'accountRef': 'account-${id(n)}',
  'provider': 'deepseek',
  'mode': 'add',
  'credentialEpoch': 1,
  'state': 'pending',
  'createdAt': _now,
  'expiresAt': _now + 300000,
};
Map<String, dynamic> account({int n = 1}) => {
  'accountRef': 'account-${id(n)}',
  'provider': 'deepseek',
  'state': 'enabled',
  'credentialEpoch': 1,
  'createdAt': _now,
  'updatedAt': _now,
  'authorization': 'configured_not_verified',
  'providerIdentity': 'unknown',
  'plan': 'unknown',
  'meterStatus': 'unknown',
  'balance': null,
  'tokenUsage': null,
};
Map<String, dynamic> balance(ProviderFixtureScope s) => {
  'provider': 'deepseek',
  'accountRef': 'account-${id(1)}',
  'runtimeId': s.runtimeId,
  'credentialEpoch': 1,
  'source': 'deepseek_user_balance',
  'meter': 'api_prepaid_balance',
  'status': 'observed',
  'observedAt': _now,
  'accountIdentity': 'not_returned',
  'plan': 'unknown',
  'tokenUsage': 'unknown',
  'apiAvailable': true,
  'balances': [
    {
      'currency': 'CNY',
      'totalBalance': '12.340000000000000001',
      'grantedBalance': '0.00',
      'toppedUpBalance': '12.34',
    },
    {
      'currency': 'USD',
      'totalBalance': '0',
      'grantedBalance': '0',
      'toppedUpBalance': '0',
    },
  ],
  'synthetic': true,
};

class Fixture {
  final Process p;
  final StreamIterator<String> lines;
  final ProviderAccountFixtureApi api;
  Fixture(this.p, this.lines, this.api);
  static Future<Fixture> start(bool enabled) async {
    final p = await Process.start('node', [
      '../../tests/provider_account_dart_fixture.mjs',
      enabled ? 'enabled' : 'disabled',
    ]);
    p.stderr.drain<void>();
    final lines = StreamIterator(
      p.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    try {
      do {
        if (!await lines.moveNext().timeout(const Duration(seconds: 15))) {
          throw StateError('fixture absent');
        }
      } while (!lines.current.startsWith('{"type":"ready"'));
      final v = jsonDecode(lines.current), s = v['scope'];
      if (v['type'] != 'ready') throw StateError('fixture absent');
      return Fixture(
        p,
        lines,
        ProviderAccountFixtureApi(
          scope: (
            runtimeId: s['runtimeId'],
            instanceId: s['instanceId'],
            port: s['port'],
            journalId: s['journalId'],
          ),
          fixtureAdminToken: v['token'],
        ),
      );
    } catch (_) {
      p.kill();
      await lines.cancel();
      rethrow;
    }
  }

  Future<Map<String, dynamic>> command(String text) async {
    p.stdin.writeln(text);
    await p.stdin.flush();
    if (!await lines.moveNext().timeout(const Duration(seconds: 10))) {
      throw StateError('fixture absent');
    }
    return jsonDecode(lines.current);
  }

  Future<void> approve(ProviderFixtureIntent i) async {
    expect(
      (await command(
        jsonEncode({
          'type': 'approve',
          'scope': scopeJson(i.scope),
          'action': i.action.name,
          'params': i.params,
        }),
      ))['type'],
      'approved',
    );
  }

  Future<ProviderFixtureValue> execute(ProviderFixtureIntent i) async {
    if (i.action != ProviderFixtureAction.status) await approve(i);
    return api.perform(
      i,
      scopeCurrent: () => true,
      confirmed: i.action != ProviderFixtureAction.status,
    );
  }

  Future<ProviderFixtureStatus> status() async =>
      await execute(ProviderFixtureIntent.status(api.scope))
          as ProviderFixtureStatus;
  Future<void> close() async {
    api.close();
    p.stdin.writeln('stop');
    await p.stdin.flush();
    await p.stdin.close();
    await lines.cancel();
    expect(await p.exitCode.timeout(const Duration(seconds: 15)), 0);
  }
}

Matcher failure(ProviderFixtureFailure kind) =>
    throwsA(isA<ProviderFixtureError>().having((x) => x.kind, 'kind', kind));

class FakeHost {
  final HttpServer server;
  final ProviderFixtureScope s;
  final List<String> paths = [];
  final List<String?> auth = [];
  bool wrongJournal = false, dropProof = false, malformed = false, hold = false;
  final entered = Completer<void>(), release = Completer<void>();
  FakeHost._(this.server, this.s);
  static Future<FakeHost> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final h = FakeHost._(server, scope(server.port));
    server.listen(h.handle);
    return h;
  }

  Future<void> handle(HttpRequest req) async {
    paths.add(req.uri.path);
    auth.add(req.headers.value('authorization'));
    final res = req.response;
    res.headers.contentType = ContentType.json;
    res.headers.set('cache-control', 'no-store');
    Object data;
    if (req.uri.path == '/api/health') {
      data = {
        'ok': true,
        'protocol': 1,
        'mode': 'local-demo-marker',
        'host': '127.0.0.1',
        'capabilities': [
          'host-proof-v1',
          'journal-proof-v1',
          providerFixtureCapability,
        ],
      };
    } else if (req.uri.path == '/api/host/identity') {
      final nonce = req.uri.queryParameters['challenge']!;
      final j = wrongJournal ? 'c' * 64 : s.journalId;
      final fields = [s.runtimeId, s.instanceId, s.port.toString(), nonce];
      data = {
        'runtimeId': s.runtimeId,
        'instanceId': s.instanceId,
        'port': s.port,
        'nonce': nonce,
        'proof': mac(['axis/host-proof/v1', ...fields].join('\n')),
        'journalId': j,
        'journalProof': mac(['axis/journal-proof/v1', ...fields, j].join('\n')),
      };
      if (dropProof) {
        // Valid exact proof with a lying keepalive header, but socket is closed
        // immediately afterwards. Any reconnect must fail before bearer.
        final socket = await res.detachSocket(writeHeaders: false);
        final raw = utf8.encode(jsonEncode(data));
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
      if (hold) {
        entered.complete();
        await release.future;
      }
      data = malformed
          ? {...envelope(s, attempt()), 'credentialRef': 'nativecred-private'}
          : envelope(s, attempt());
    }
    try {
      res.write(jsonEncode(data));
      await res.close();
    } catch (_) {}
  }

  Future<void> close() async {
    if (!release.isCompleted) release.complete();
    await server.close(force: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  test(
    'strict canonical response, precise decimals, age and secret rejection',
    () {
      final s = scope(40000),
          a = ProviderFixtureAccount.parse(
            account(),
            s,
            listing: false,
            now: _now,
          );
      final i = ProviderFixtureIntent.selected(
        a,
        ProviderFixtureAction.refresh,
        id(7),
      );
      final v = parseProviderFixtureResponse(
        envelope(s, balance(s)),
        i,
        now: _now,
      ) as ProviderFixtureBalanceResult;
      expect(v.balance.balances!.first.totalBalance, '12.340000000000000001');
      expect(v.balance.balances!.last.totalBalance, '0');
      expect(v.balance.synthetic, true);
      final stale = parseProviderFixtureResponse(
        envelope(s, balance(s)),
        i,
        now: _now + 300001,
      ) as ProviderFixtureBalanceResult;
      expect(stale.balance.status, 'stale');
      expect(stale.balance.balances, isNull);
      for (final bad in [
        {...balance(s), 'accountRef': 'account-${id(2)}'},
        {...balance(s), 'credentialEpoch': 2},
        {...balance(s), 'synthetic': false},
        {...balance(s), 'credentialRef': 'nativecred-private'},
        {...balance(s), 'observedAt': _now + 6000},
        {...balance(s), 'status': 'stale'},
        {
          ...balance(s),
          'balances': [
            {
              'currency': 'CNY',
              'totalBalance': 0,
              'grantedBalance': '0',
              'toppedUpBalance': '0',
            },
          ],
        },
      ]) {
        expect(
          () => parseProviderFixtureResponse(envelope(s, bad), i, now: _now),
          throwsFormatException,
        );
      }
      for (final invalid in [
        '{"a":1,"a":1}',
        '{"a":1,"\\u0061":1}',
        '{"a":1.0, "b":2}',
        '{"a":1e0}',
      ]) {
        expect(
          () => decodeProviderFixtureJson(utf8.encode(invalid)),
          throwsFormatException,
        );
      }
      final unknown = {
        ...balance(s),
        'status': 'not_queried',
        'observedAt': null,
        'apiAvailable': null,
        'balances': null,
      };
      final status = parseProviderFixtureResponse(
        envelope(s, {
          'accounts': [
            {...account(), 'balanceSnapshot': unknown},
          ],
          'attempts': [],
        }),
        ProviderFixtureIntent.status(s),
        now: _now,
      ) as ProviderFixtureStatus;
      expect(status.accounts.single.balanceSnapshot!.balances, isNull);
      expect(
        () => parseProviderFixtureResponse(envelope(s, unknown), i, now: _now),
        throwsFormatException,
      );
      expect(
        () => parseProviderFixtureResponse(
          envelope(s, {
            'accounts': [],
            'attempts': [
              attempt(),
              {...attempt(), 'attemptId': id(2)},
            ],
          }),
          ProviderFixtureIntent.status(s),
          now: _now,
        ),
        throwsFormatException,
      );
      expect(
        () => ProviderFixtureAccount.parse(
          {...account(), 'key': 'secret'},
          s,
          listing: false,
          now: _now,
        ),
        throwsFormatException,
      );
    },
  );
  test('expired attempts can be cancelled but never completed; local clock rollback closes the client', () async {
    final s = scope(40000);
    final raw = {
      ...attempt(),
      'state': 'expired',
      'createdAt': _now - 300001,
      'expiresAt': _now - 1,
    };
    final expired = ProviderFixtureAttempt.parse(raw, s);
    expect(
      () => ProviderFixtureIntent.binding(
        expired,
        id(1),
        cancel: false,
        authorizationExpiresAt: _now + 600000,
      ),
      throwsFormatException,
    );
    final cancel = ProviderFixtureIntent.binding(expired, id(2), cancel: true);
    expect(cancel.params, {
      'actorId': 'host-admin',
      'accountRef': expired.accountRef,
      'credentialEpoch': 1,
      'attemptId': expired.attemptId,
      'intentId': id(2),
      'confirm': true,
    });
    final result = parseProviderFixtureResponse(
      envelope(s, {...raw, 'state': 'cancelled'}),
      cancel,
      now: _now,
    ) as ProviderFixtureAttemptResult;
    expect(result.attempt.state, 'cancelled');
    final h = await FakeHost.start();
    addTearDown(h.close);
    var clockReads = 0;
    final api = ProviderAccountFixtureApi(
      scope: h.s,
      fixtureAdminToken: _token,
      clock: () => clockReads++ == 0 ? _now : _now - 1,
    );
    addTearDown(api.close);
    await expectLater(
      api.perform(
        ProviderFixtureIntent.begin(h.s, id(1)),
        scopeCurrent: () => true,
        confirmed: true,
      ),
      failure(ProviderFixtureFailure.unknown),
    );
    expect(api.mutationUnconfirmed, true);
    await expectLater(
      api.perform(ProviderFixtureIntent.status(h.s), scopeCurrent: () => true),
      failure(ProviderFixtureFailure.notSent),
    );
    expect(
      h.paths.where((x) => x.startsWith('/api/host/provider-accounts')).length,
      1,
    );
  });
  test(
    'actual default managed fixture-disabled host: no provider requests',
    () async {
      final f = await Fixture.start(false);
      addTearDown(f.close);
      await expectLater(f.status(), failure(ProviderFixtureFailure.notSent));
      expect(await f.command('counts'), {
        'type': 'counts',
        'nativeCalls': 0,
        'balanceCalls': 0,
      });
    },
  );
  test('actual managed fixture: explicit separate add/cancel/refresh/reauthorize/disable/revoke; fake UI approval metadata only', () async {
    final f = await Fixture.start(true);
    addTearDown(f.close);
    final s = f.api.scope;
    expect((await f.status()).accounts, isEmpty);
    final begin = ProviderFixtureIntent.begin(s, id(1));
    await expectLater(
      f.api.perform(begin, scopeCurrent: () => true),
      failure(ProviderFixtureFailure.notSent),
    );
    final a = (await f.execute(begin) as ProviderFixtureAttemptResult).attempt;
    final b = (await f.execute(
      ProviderFixtureIntent.begin(s, id(2)),
    ) as ProviderFixtureAttemptResult).attempt;
    expect(a.accountRef, isNot(b.accountRef));
    expect((await f.status()).accounts, isEmpty);
    expect(await f.command('counts'), {
      'type': 'counts',
      'nativeCalls': 0,
      'balanceCalls': 0,
    });
    // Fake native UI consent channel receives exact selected public metadata,
    // never key/ref. It does not mint credential authority; host fixture owns it.
    const channel = MethodChannel('axis/test-provider-fixture-consent');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'confirm');
      expect(call.arguments, {
        'scope': scopeJson(s),
        'accountRef': a.accountRef,
        'credentialEpoch': a.credentialEpoch,
        'attemptId': a.attemptId,
      });
      return {'confirmed': true};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final decision = await channel.invokeMapMethod<String, dynamic>('confirm', {
      'scope': scopeJson(s),
      'accountRef': a.accountRef,
      'credentialEpoch': a.credentialEpoch,
      'attemptId': a.attemptId,
    });
    expect(decision, {'confirmed': true});
    final add = ProviderFixtureIntent.binding(
      a,
      id(3),
      cancel: false,
      authorizationExpiresAt: DateTime.now().millisecondsSinceEpoch + 600000,
    );
    final c = (await f.execute(add) as ProviderFixtureAccountResult).account;
    final d = (await f.execute(
      ProviderFixtureIntent.binding(
        b,
        id(4),
        cancel: false,
        authorizationExpiresAt: DateTime.now().millisecondsSinceEpoch + 600000,
      ),
    ) as ProviderFixtureAccountResult).account;
    expect(c.authorization, 'configured_not_verified');
    expect(
      (await f.status()).accounts
          .map((x) => x.balanceSnapshot?.status)
          .toList(),
      ['not_queried', 'not_queried'],
    );
    expect(await f.command('counts'), {
      'type': 'counts',
      'nativeCalls': 2,
      'balanceCalls': 0,
    });
    final refresh = ProviderFixtureIntent.selected(
      c,
      ProviderFixtureAction.refresh,
      id(5),
    );
    final money =
        (await f.execute(refresh) as ProviderFixtureBalanceResult).balance;
    expect(money.synthetic, true);
    expect(money.balances!.single.currency, 'CNY');
    expect(money.balances!.single.totalBalance, '12.34');
    await expectLater(
      f.api.perform(refresh, scopeCurrent: () => true, confirmed: true),
      failure(ProviderFixtureFailure.notSent),
    );
    final list = (await f.status()).accounts;
    expect(
      list
          .firstWhere((x) => x.accountRef == c.accountRef)
          .balanceSnapshot
          ?.status,
      'observed',
    );
    expect(
      list
          .firstWhere((x) => x.accountRef == d.accountRef)
          .balanceSnapshot
          ?.status,
      'not_queried',
    );
    final renew = (await f.execute(
      ProviderFixtureIntent.selected(
        c,
        ProviderFixtureAction.reauthorize,
        id(6),
      ),
    ) as ProviderFixtureAttemptResult).attempt;
    expect(renew.credentialEpoch, 2);
    final cancelled = await f.execute(
      ProviderFixtureIntent.binding(renew, id(7), cancel: true),
    ) as ProviderFixtureAttemptResult;
    expect(cancelled.attempt.state, 'cancelled');
    expect(
      (await f.status()).accounts
          .firstWhere((x) => x.accountRef == c.accountRef)
          .balanceSnapshot,
      isNull,
    );
    final disabled = (await f.execute(
      ProviderFixtureIntent.selected(d, ProviderFixtureAction.disable, id(8)),
    ) as ProviderFixtureAccountResult).account;
    expect(disabled.state, 'disabled');
    final revoked = await f.execute(
      ProviderFixtureIntent.selected(
        disabled,
        ProviderFixtureAction.revoke,
        id(9),
      ),
    ) as ProviderFixtureAccountResult;
    expect(revoked.account.state, 'revoked');
    expect(await f.command('counts'), {
      'type': 'counts',
      'nativeCalls': 2,
      'balanceCalls': 1,
    });
  });
  test('wrong journal and same-socket proof disconnect prevent any new bearer connection', () async {
    for (final drop in [false, true]) {
      final h = await FakeHost.start();
      addTearDown(h.close);
      h.wrongJournal = !drop;
      h.dropProof = drop;
      final api = ProviderAccountFixtureApi(
        scope: h.s,
        fixtureAdminToken: _token,
      );
      addTearDown(api.close);
      await expectLater(
        api.perform(
          ProviderFixtureIntent.begin(h.s, id(1)),
          scopeCurrent: () => true,
          confirmed: true,
        ),
        drop
            ? throwsA(isA<ProviderFixtureError>())
            : failure(ProviderFixtureFailure.notSent),
      );
      expect(h.paths, ['/api/health', '/api/host/identity']);
      expect(h.auth, [null, null]);
    }
  });
  test('malformed success and in-flight cancel are unknown, no replay or new mutation', () async {
    for (final cancel in [false, true]) {
      final h = await FakeHost.start();
      addTearDown(h.close);
      h.malformed = !cancel;
      h.hold = cancel;
      final api = ProviderAccountFixtureApi(
        scope: h.s,
        fixtureAdminToken: _token,
      );
      addTearDown(api.close);
      final future = api.perform(
        ProviderFixtureIntent.begin(h.s, id(1)),
        scopeCurrent: () => true,
        confirmed: true,
      );
      final check = expectLater(
        future,
        failure(ProviderFixtureFailure.unknown),
      );
      if (cancel) {
        await h.entered.future.timeout(const Duration(seconds: 5));
        api.cancelRequests();
        h.release.complete();
      }
      await check;
      expect(api.mutationUnconfirmed, true);
      await expectLater(
        api.perform(
          ProviderFixtureIntent.begin(h.s, id(2)),
          scopeCurrent: () => true,
          confirmed: true,
        ),
        failure(ProviderFixtureFailure.notSent),
      );
      expect(h.paths, [
        '/api/health',
        '/api/host/identity',
        '/api/host/provider-accounts/begin',
      ]);
      expect(h.auth.take(2), [null, null]);
      expect(h.auth.last, 'Bearer $_token');
    }
  });
}
