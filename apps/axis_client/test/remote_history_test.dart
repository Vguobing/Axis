import 'dart:async';
import 'dart:convert';

import 'package:axis_client/axis_api.dart' show Json, AxisApiError;
import 'package:axis_client/native_remote_wire.dart';
import 'package:axis_client/remote_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'remote_session_test.dart' as f;

const _session = 'session-one';
const _path = '/api/sessions/$_session/history?beforeSeq=101&limit=50';
const _health = {
  'ok': true,
  'transport': 'synthetic-remote-tls-v1',
  'capabilities': ['history-v1'],
};

Json _state([String selected = _session]) {
  final state = f.stateBody();
  state['workbench'] = {
    ...state['workbench'] as Map,
    'projects': [
      {'id': 'project-one', 'name': 'Synthetic'},
    ],
    'sessions': [
      for (final id in [_session, 'session-two'])
        {
          'id': id,
          'projectId': 'project-one',
          'title': id,
          'messageCount': 200,
          'pendingCount': 0,
        },
    ],
    'selectedSessionId': selected,
  };
  return state;
}

Json _message(int seq, [String session = _session]) => {
  'seq': seq,
  'id': 'msg-$seq',
  'sessionId': session,
  'role': 'assistant',
  'body': 'Synthetic $seq',
  'createdAt': f.clock,
  'actionId': null,
};
Json _page({String session = _session, List<Json>? rows}) => {
  'sessionId': session,
  'messages': rows ?? [for (var i = 51; i <= 100; i++) _message(i, session)],
  'hasMore': true,
  'nextBeforeSeq': 51,
};
Matcher _fixed(String code) =>
    isA<RemoteTransportException>().having((e) => e.code, 'code', code);
Matcher _read(String code) =>
    isA<AxisApiError>().having((e) => e.code, 'code', code);

class _Fixture {
  final wire = f.FakeWire();
  Object health = _health;
  int healthStatus = 200;
  String selected = _session;
  FutureOr<RemoteWireResponse> Function()? nextHistory;
  _Fixture() {
    wire.onRequest = (call) {
      if (call.path == f.healthPath) return f.jsonReply(healthStatus, health);
      if (call.path.startsWith(f.statePath)) {
        return f.jsonReply(200, _state(selected));
      }
      if (call.path == _path) {
        return nextHistory?.call() ?? f.jsonReply(200, _page());
      }
      return wire.normal(call);
    };
  }
  Future<RemoteSession> verified() => f.verified(wire);
  Future<RemoteSession> enabled() async {
    final session = await verified();
    expect(await session.discoverHistory(), true);
    return session;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('legacy and malformed optional health never enable history, discovery only after verified actor, once', () async {
    for (final legacy in <Object>[
      {'ok': true, 'transport': 'synthetic-remote-tls-v1'},
      {
        ..._health,
        'capabilities': ['history-v1', 'history-v1'],
      },
      {
        ..._health,
        'capabilities': ['history-v2'],
      },
      {..._health, 'transport': 'other'},
      {..._health, 'extra': true},
      {..._health, 'ok': false},
    ]) {
      final fixture = _Fixture()..health = legacy;
      final s = await f.opened(fixture.wire);
      await expectLater(s.discoverHistory(), throwsA(_fixed('invalid_input')));
      expect(fixture.wire.calls.where((x) => x.path == f.healthPath), isEmpty);
      await s.restore(actorId: f.actor, token: f.token);
      await expectLater(
        s.history(_session, 101, 50),
        throwsA(_read('history_unavailable')),
      );
      expect(await s.discoverHistory(), false);
      expect(await s.discoverHistory(), false);
      expect(s.historyCapabilityChecked, true);
      expect(s.isActorVerified, true);
      expect(s.isClosed, false);
      expect(
        fixture.wire.calls.where((x) => x.path == f.healthPath),
        hasLength(1),
      );
      final health = fixture.wire.calls.firstWhere(
        (x) => x.path == f.healthPath,
      );
      expect(health.bearer, isNull);
      expect(health.body, isNull);
      expect(await s.state(), isA<RemoteResponse>());
      await s.close();
    }
    final failure = _Fixture()..healthStatus = 500;
    final s = await failure.verified();
    expect(await s.discoverHistory(), false);
    expect(s.isActorVerified, true);
    expect(await s.discoverHistory(), false);
    expect(
      failure.wire.calls.where((x) => x.path == f.healthPath),
      hasLength(1),
    );
  });

  test('advertised capability, exact cursor binding, native request single-flight and selected session gate', () async {
    final fixture = _Fixture(), s = await fixture.enabled();
    final before = fixture.wire.calls.length;
    for (final arguments in [
      ('session-two', 101, 50),
      (_session, 0, 50),
      (_session, 101, 51),
      (_session, 9007199254740992, 50),
    ]) {
      await expectLater(
        s.history(arguments.$1, arguments.$2, arguments.$3),
        throwsA(_fixed('invalid_input')),
      );
    }
    await expectLater(
      s.request('GET', _path),
      throwsA(_fixed('invalid_input')),
    );
    expect(fixture.wire.calls.length, before);
    final result = await s.history(_session, 101, 50);
    expect(result.messages.length, 50);
    expect(result.nextBeforeSeq, 51);
    expect(fixture.wire.calls.skip(before).map((x) => x.path), [
      f.identityPath,
      _path,
    ]);
    expect(fixture.wire.calls[before].bearer, isNull);
    expect(fixture.wire.calls.last.bearer, f.token);
    expect(fixture.wire.calls.last.body, isNull);

    final gate = Completer<RemoteWireResponse>();
    fixture.nextHistory = () => gate.future;
    final inflight = s.history(_session, 101, 50);
    await f.until(
      () =>
          fixture.wire.calls.last.path == _path &&
          fixture.wire.calls.length > before + 2,
    );
    await expectLater(s.state(), throwsA(_fixed('busy')));
    gate.complete(f.jsonReply(200, _page()));
    await inflight;
    fixture.selected = 'session-two';
    await s.state(sessionId: 'session-two');
    await expectLater(
      s.history(_session, 101, 50),
      throwsA(_fixed('invalid_input')),
    );
    expect(await s.discoverHistory(), true);
    expect(
      fixture.wire.calls.where((x) => x.path == f.healthPath),
      hasLength(1),
    );
  });

  test('read rejections are sanitized and ordinary failure does not invalidate existing actor', () async {
    final fixture = _Fixture(), s = await fixture.enabled();
    for (final bad in <Json>[
      _page(session: 'session-two'),
      _page(rows: [for (var i = 51; i <= 100; i++) _message(151 - i)]),
      {..._page(), 'nextBeforeSeq': 99},
      {
        ..._page(),
        'messages': [..._page()['messages'] as List, _message(101)],
      },
    ]) {
      fixture.nextHistory = () => f.jsonReply(200, bad);
      await expectLater(
        s.history(_session, 101, 50),
        throwsA(_read('history_invalid_page')),
      );
      expect(s.isActorVerified, true);
    }
    fixture.nextHistory = () =>
        f.jsonReply(500, {'error': 'secret host diagnostic'});
    await expectLater(
      s.history(_session, 101, 50),
      throwsA(_read('history_read_failed')),
    );
    expect(s.isClosed, false);
    fixture.nextHistory = () =>
        f.jsonReply(404, {'error': 'session_not_found'});
    await expectLater(
      s.history(_session, 101, 50),
      throwsA(_read('session_not_found')),
    );
    expect(s.historySupported, true);
    fixture.nextHistory = () => f.jsonReply(404, {'error': 'not_found'});
    await expectLater(
      s.history(_session, 101, 50),
      throwsA(_read('not_found')),
    );
    expect(s.historySupported, false);
    final before = fixture.wire.calls.length;
    await expectLater(
      s.history(_session, 101, 50),
      throwsA(_read('history_unavailable')),
    );
    expect(await s.discoverHistory(), false);
    expect(fixture.wire.calls.length, before);
    expect(s.isActorVerified, true);
  });

  test('401 403 409 and identity mismatch close; late history response never publishes', () async {
    for (final status in [401, 403, 409]) {
      final fixture = _Fixture(), s = await fixture.enabled();
      fixture.nextHistory = () =>
          f.jsonReply(status, {'error': 'unauthorized'});
      await expectLater(
        s.history(_session, 101, 50),
        throwsA(_read('remote_rejected')),
      );
      expect(s.isClosed, true);
      expect(s.historySupported, false);
      expect(s.actorId, isNull);
    }
    final stale = _Fixture(), staleSession = await stale.enabled();
    stale.wire.onRequest = (call) => call.path == f.identityPath
        ? f.jsonReply(200, {...f.identity(), 'journalId': 'd' * 64})
        : f.jsonReply(200, _page());
    final before = stale.wire.calls.length;
    await expectLater(
      staleSession.history(_session, 101, 50),
      throwsA(_fixed('identity_denied')),
    );
    expect(stale.wire.calls.length, before + 1);
    expect(stale.wire.calls.last.bearer, isNull);
    expect(staleSession.isClosed, true);
    final late = _Fixture(), lateSession = await late.enabled();
    final gate = Completer<RemoteWireResponse>();
    late.nextHistory = () => gate.future;
    final load = lateSession.history(_session, 101, 50);
    final denial = expectLater(load, throwsA(_fixed('closed')));
    await f.until(() => late.wire.calls.last.path == _path);
    await lateSession.close();
    gate.complete(f.jsonReply(200, _page()));
    await denial;
    expect(lateSession.isClosed, true);
  });

  test('actual NativeRemoteWire method-channel fixture keeps health and identity public, read authenticated', () async {
    const channel = MethodChannel('axis/test-remote-history-session');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final requests = <Map>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'open') return {'handle': f.FakeWire.handle};
      if (call.method == 'close') return null;
      final args = call.arguments as Map;
      requests.add(args);
      final path = args['path'];
      final body = switch (path) {
        f.identityPath => f.identity(),
        f.statePath => _state(),
        f.healthPath => _health,
        _path => _page(),
        _ => throw StateError('Unexpected synthetic path'),
      };
      return {
        'status': 200,
        'body': Uint8List.fromList(utf8.encode(jsonEncode(body))),
      };
    });
    final s = RemoteSession(
      scope: f.scope,
      wire: const NativeRemoteWire(channel: channel),
      now: () => f.clock,
    );
    try {
      await s.open();
      await s.restore(actorId: f.actor, token: f.token);
      expect(await s.discoverHistory(), true);
      expect((await s.history(_session, 101, 50)).messages.length, 50);
      expect(requests.map((r) => r['path']), [
        f.identityPath,
        f.identityPath,
        f.statePath,
        f.identityPath,
        f.healthPath,
        f.identityPath,
        _path,
      ]);
      expect(
        requests.every((r) => r['method'] == 'GET' && r['body'] == null),
        true,
      );
      expect(
        requests
            .where(
              (r) => r['path'] == f.identityPath || r['path'] == f.healthPath,
            )
            .every((r) => r['bearer'] == null),
        true,
      );
      expect(
        requests
            .where((r) => r['path'] == f.statePath || r['path'] == _path)
            .every((r) => r['bearer'] == f.token),
        true,
      );
    } finally {
      await s.close();
      messenger.setMockMethodCallHandler(channel, null);
    }
  });
}
