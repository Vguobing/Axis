import 'dart:convert';
import 'dart:io';

import 'package:axis_client/remote_transport.dart';

void check(bool condition, String label) {
  if (!condition) throw StateError(label);
}

Future<void> refused(Future<void> Function() run, String label) async {
  var denied = false;
  try {
    await run();
  } catch (_) {
    denied = true;
  }
  check(denied, label);
}

Future<void> main(List<String> args) async {
  // Private synthetic fixture file only. Never print request, invitation,
  // credentials, raw exceptions or stack traces.
  String stage = 'load';
  RemoteTransport? transport;
  try {
    check(args.length == 1, 'arguments');
    final fixture = jsonDecode(
      File(args.single).readAsStringSync(),
    ) as Map<String, dynamic>;
    final scopeJson = fixture['scope'] as Map<String, dynamic>;
    final mode = fixture['mode'] as String;
    if (mode == 'invalidScope') {
      stage = 'invalid scope';
      await refused(() async {
        RemoteScope.fromJson(scopeJson, allowTestLoopback: true);
      }, stage);
    } else {
      final scope = RemoteScope.fromJson(scopeJson, allowTestLoopback: true);
      final timeout = Duration(
        milliseconds: fixture['timeoutMs'] as int? ?? 5000,
      );
      if (mode == 'rejectOpenHold') {
        stage = 'stalled TLS deadline';
        var timedOut = false;
        try {
          transport = await RemoteTransport.open(scope, timeout: timeout);
        } on RemoteTransportException catch (error) {
          timedOut = error.code == 'timeout';
        }
        check(timedOut, stage);
        stdout.writeln('TIMEOUT_OBSERVED');
        await stdout.flush();
        await Future<void>.delayed(const Duration(milliseconds: 1600));
      } else if (mode == 'rejectOpen') {
        stage = 'reject TLS or public identity';
        await refused(() async {
          transport = await RemoteTransport.open(scope, timeout: timeout);
        }, stage);
      } else {
        stage = 'open';
        final active = await RemoteTransport.open(scope, timeout: timeout);
        transport = active;
        if (mode == 'good') {
          stage = 'one-time pair';
          final invitation = RemoteInvitation.fromJson(
            fixture['invitation'] as Map<String, dynamic>,
            allowTestLoopback: true,
          );
          final paired = await active.pair(
            invitation,
            name: 'Synthetic Dart phone',
          );
          check(paired.status == 201, 'pair status');
          final token = paired.body['token'] as String;
          final id = paired.body['device']['id'] as String;
          check(id.startsWith('remote-'), 'enrollment');
          final replayProbe = await RemoteTransport.open(
            scope,
            timeout: timeout,
          );
          try {
            final replay = await replayProbe.pair(
              invitation,
              name: 'Replay phone',
            );
            check(replay.status == 401, 'host pair replay denied');
          } finally {
            replayProbe.close();
          }
          stage = 'state';
          final state = await active.request('GET', '/api/state', token: token);
          check(
            state.status == 200 &&
                state.body['device']['id'] == id &&
                state.body['device']['role'] == 'approver',
            'actor',
          );
          stage = 'reject alternate actor token';
          await refused(() async {
            await active.request(
              'GET',
              '/api/state',
              token: fixture['alternateToken'] as String,
              expectedActorId: id,
            );
          }, stage);
          final actions = (fixture['actions'] as List)
              .cast<Map<String, dynamic>>();
          final results = <Map<String, dynamic>>[];
          for (var i = 0; i < actions.length; i++) {
            stage = 'decision $i';
            final action = actions[i];
            final binding = <String, dynamic>{
              'decisionId': (fixture['decisionIds'] as List)[i],
              'revision': action['revision'],
              'digest': action['digest'],
              'choice': i == 0 ? 'reject' : 'approve',
            };
            final result = await active.request(
              'POST',
              '/api/actions/${action['id']}/decisions',
              data: binding,
              token: token,
            );
            check(
              result.status == 200 &&
                  result.body['effectCount'] == i &&
                  result.body['decidedBy'] == id,
              'decision actor/effect',
            );
            results.add({
              'type': 'decision',
              'actionId': action['id'],
              ...binding,
            });
          }
          stage = 'reconnect and lookup';
          active.close();
          final reconnected = await RemoteTransport.open(
            scope,
            timeout: timeout,
          );
          transport = reconnected;
          stage = 'reject mutation before actor state';
          await refused(() async {
            await reconnected.request(
              'POST',
              '/api/recovery/lookup',
              data: results.first,
              token: token,
              expectedActorId: id,
            );
          }, stage);
          final recoveredState = await reconnected.request(
            'GET',
            '/api/state',
            token: token,
            expectedActorId: id,
          );
          check(
            recoveredState.status == 200 &&
                recoveredState.body['device']['id'] == id,
            'reconnect actor',
          );
          for (var i = 0; i < results.length; i++) {
            final receipt = await reconnected.request(
              'POST',
              '/api/recovery/lookup',
              data: results[i],
              token: token,
              expectedActorId: id,
            );
            check(
              receipt.status == 200 &&
                  receipt.body['state'] == 'committed' &&
                  receipt.body['result']['effectCount'] == i,
              'exact receipt',
            );
          }
        } else if (mode == 'mutableIntent') {
          stage = 'fixture pair';
          final invitation = RemoteInvitation.fromJson(
            fixture['invitation'] as Map<String, dynamic>,
            allowTestLoopback: true,
          );
          final paired = await active.pair(
            invitation,
            name: 'Synthetic Dart phone',
          );
          final token = paired.body['token'] as String;
          final actorId = paired.body['device']['id'] as String;
          final state = await active.request(
            'GET',
            '/api/state',
            token: token,
            expectedActorId: actorId,
          );
          check(state.status == 200, 'fixture state');
          stage = 'immutable intent';
          final mutable = <String, dynamic>{
            'requestId': fixture['requestId'],
            'body': 'original synthetic intent',
          };
          final future = active.request(
            'POST',
            '/api/sessions/demo/messages',
            data: mutable,
            token: token,
            expectedActorId: actorId,
          );
          mutable['body'] = 'changed after invocation';
          final result = await future;
          check(result.status == 201, 'fixture message response');
        } else if (mode == 'rejectPair') {
          final invitation = RemoteInvitation.fromJson(
            fixture['invitation'] as Map<String, dynamic>,
            allowTestLoopback: true,
          );
          stage = 'reject pair';
          await refused(() async {
            await active.pair(invitation, name: 'Synthetic Dart phone');
          }, stage);
        } else if (mode == 'route') {
          stage = 'deny admin route';
          await refused(() async {
            await active.request(
              'POST',
              '/api/host/stop',
              data: <String, dynamic>{},
              token: fixture['token'] as String,
            );
          }, stage);
          active.close();
          stage = 'closed transport';
          await refused(() async {
            await active.request(
              'GET',
              '/api/state',
              token: fixture['token'] as String,
            );
          }, stage);
        } else {
          throw StateError('unknown test mode');
        }
      }
    }
    stdout.writeln('PASS remote Dart fixture');
  } catch (error) {
    final suffix = error is RemoteTransportException ? ' (${error.code})' : '';
    stderr.writeln('FAIL remote Dart fixture at $stage$suffix');
    exitCode = 1;
  } finally {
    transport?.close();
  }
}
