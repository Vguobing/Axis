import 'dart:async';
import 'dart:convert';

import 'package:axis_client/remote_axis_home.dart';
import 'package:axis_client/remote_credentials.dart';
import 'package:axis_client/remote_outbox.dart';
import 'package:axis_client/remote_session.dart';
import 'package:axis_client/native_remote_wire.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'remote_session_test.dart' as f;

final _inviteText = jsonEncode(f.invitation.toJson());

final class _Credentials implements RemoteCredentialsStore {
  RemoteCredentialRecord? record;
  int loads = 0, saves = 0, forgets = 0;
  @override
  Future<RemoteCredentialRecord?> load() async {
    loads++;
    return record;
  }

  @override
  Future<void> save(RemoteCredentialRecord record) async {
    saves++;
    this.record = record;
  }

  @override
  Future<void> forget({required bool confirm}) async {
    expect(confirm, true);
    forgets++;
    record = null;
  }
}

final class _Outbox implements RemoteOutboxStore {
  final entries = <RemoteOutboxEntry>[];
  bool failRemove = false;
  int puts = 0;
  @override
  Future<List<RemoteOutboxEntry>> list(RemoteOutboxScope scope) async {
    if (entries.any((e) => e.scope != scope)) {
      throw const RemoteOutboxException('outbox_conflict');
    }
    return List.of(entries);
  }

  @override
  Future<void> put(RemoteOutboxEntry entry) async {
    puts++;
    if (!entries.contains(entry)) entries.add(entry);
  }

  @override
  Future<void> remove(RemoteOutboxEntry entry) async {
    if (failRemove) throw const RemoteOutboxException('outbox_storage');
    entries.remove(entry);
  }
}

final class _Fixture {
  final wire = f.FakeWire();
  final credentials = _Credentials();
  final outbox = _Outbox();
  final sent = <Map<String, dynamic>>[];
  final decisions = <Map<String, dynamic>>[];
  final messages = <Map<String, dynamic>>[];
  bool failNextMessage = false;
  int sequence = 1;
  final action = <String, dynamic>{
    ...f.decisionReceipt(),
    'status': 'pending',
    'effectCount': 0,
    'decidedAt': null,
    'decidedBy': null,
  }..remove('replayed');
  Completer<RemoteWireResponse>? identityGate;
  _Fixture() {
    wire.onRequest = (call) {
      if (call.path == f.identityPath && identityGate != null) {
        return identityGate!.future;
      }
      if (call.path == f.pairPath) {
        final original = f.pairBody();
        final input =
            jsonDecode(utf8.decode(call.body!)) as Map<String, dynamic>;
        return f.jsonReply(201, {
          ...original,
          'device': {...original['device'] as Map, 'name': input['name']},
        });
      }
      if (call.path.startsWith(f.statePath)) {
        final state = f.stateBody();
        state['sequence'] = sequence;
        state['workbench'] = {
          ...(state['workbench'] as Map),
          'projects': [
            {'id': 'project-one', 'name': '项目一', 'createdAt': f.clock},
          ],
          'sessions': [
            {
              'id': 'session-one',
              'projectId': 'project-one',
              'title': '测试会话',
              'updatedAt': f.clock,
              'messageCount': messages.length,
              'pendingCount': action['status'] == 'pending' ? 1 : 0,
            },
          ],
          'selectedSessionId': 'session-one',
          'messages': List.of(messages),
          'actions': [Map.of(action)],
        };
        return f.jsonReply(200, state);
      }
      if (call.path == f.messagePath) {
        expect(
          outbox.entries.any((e) => e.kind == RemoteOutboxKind.message),
          true,
        );
        final body =
            jsonDecode(utf8.decode(call.body!)) as Map<String, dynamic>;
        sent.add(body);
        if (failNextMessage) {
          failNextMessage = false;
          throw StateError('synthetic response lost');
        }
        messages.add({
          'id': 'message-${sent.length}',
          'sessionId': 'session-one',
          'role': 'user',
          'body': body['body'],
          'createdAt': f.clock,
        });
        sequence++;
        return f.jsonReply(201, f.messageReceipt());
      }
      if (call.path == f.decisionPath) {
        expect(
          outbox.entries.any((e) => e.kind == RemoteOutboxKind.decision),
          true,
        );
        final body =
            jsonDecode(utf8.decode(call.body!)) as Map<String, dynamic>;
        decisions.add(body);
        final approve = body['choice'] == 'approve';
        final receipt = {
          ...f.decisionReceipt(),
          'status': approve ? 'succeeded' : 'rejected',
          'effectCount': approve ? 1 : 0,
        };
        action.addAll(receipt);
        action.remove('replayed');
        sequence++;
        return f.jsonReply(200, receipt);
      }
      if (call.path == f.recoveryPath) {
        return f.jsonReply(200, {'state': 'not_recorded'});
      }
      return wire.normal(call);
    };
  }

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: RemoteAxisHome(
          english: false,
          pollInterval: Duration.zero,
          now: () => f.clock,
          credentialStore: credentials,
          outboxStore: outbox,
          sessionFactory: (scope) =>
              RemoteSession(scope: scope, wire: wire, now: () => f.clock),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pair(WidgetTester tester, {bool remember = false}) async {
    await tester.enterText(
      find.byKey(const ValueKey('remote-invitation')),
      _inviteText,
    );
    await tester.pumpAndSettle();
    if (remember) {
      await tester.tap(find.byKey(const ValueKey('remote-remember')));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(find.byKey(const ValueKey('remote-pair')));
    await tester.tap(find.byKey(const ValueKey('remote-pair')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('composer')), findsOneWidget);
  }

  Future<void> send(WidgetTester tester, String body) async {
    await tester.enterText(find.byKey(const ValueKey('composer')), body);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('send')));
    await tester.pumpAndSettle();
  }
}

void main() {
  test('compact invite rejects duplicate, noncanonical and expired values', () {
    expect(parseRemoteInvitation(_inviteText, now: f.clock).scope, f.scope);
    final duplicate =
        '${_inviteText.substring(0, _inviteText.length - 1)},"v":1}';
    for (final text in [
      duplicate,
      ' $_inviteText',
      jsonEncode({...f.invitation.toJson(), 'expiresAt': f.clock}),
    ]) {
      expect(
        () => parseRemoteInvitation(text, now: f.clock),
        throwsFormatException,
      );
    }
  });

  testWidgets(
    '390px explicit pair defaults off, no stored credential read, send and reject use durable gate',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      expect(fixture.credentials.loads, 0);
      expect(
        tester
            .widget<CheckboxListTile>(
              find.byKey(const ValueKey('remote-remember')),
            )
            .value,
        false,
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('remote-invitation')))
            .obscureText,
        true,
      );
      await fixture.pair(tester);
      expect(fixture.credentials.saves, 0);
      expect(find.byKey(const ValueKey('create-demo-project')), findsNothing);
      expect(
        find.byKey(const ValueKey('axis-workspace-more-menu')),
        findsNothing,
      );
      await fixture.send(tester, '实际合成消息');
      expect(fixture.sent.single['body'], '实际合成消息');
      expect(fixture.outbox.entries, isEmpty);
      expect(find.text('实际合成消息'), findsOneWidget);
      await tester.tap(find.text('审批'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(OutlinedButton, '拒绝'));
      await tester.pumpAndSettle();
      expect(find.text('确认拒绝'), findsOneWidget);
      expect(fixture.decisions, isEmpty);
      await tester.tap(find.widgetWithText(FilledButton, '确认'));
      await tester.pumpAndSettle();
      expect(fixture.decisions.single['choice'], 'reject');
      expect(fixture.outbox.entries, isEmpty);
      expect(find.text('已拒绝'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'remember requires explicit opt-in; disconnect does not auto-load, saved restore explicit',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      await fixture.pair(tester, remember: true);
      expect(fixture.credentials.saves, 1);
      await tester.tap(find.byKey(const ValueKey('remote-disconnect')));
      await tester.pumpAndSettle();
      expect(fixture.credentials.loads, 0);
      await tester.ensureVisible(
        find.byKey(const ValueKey('remote-restore-saved')),
      );
      await tester.tap(find.byKey(const ValueKey('remote-restore-saved')));
      await tester.pumpAndSettle();
      expect(fixture.credentials.loads, 1);
      expect(find.byKey(const ValueKey('composer')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unknown send retains entry; explicit reconnect, lookup, exact text and confirmation retry same key',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      await fixture.pair(tester);
      fixture.failNextMessage = true;
      await fixture.send(tester, '仅此原消息');
      expect(fixture.outbox.entries, hasLength(1));
      final entry = fixture.outbox.entries.single;
      expect(fixture.sent, hasLength(1));
      expect(
        find.byKey(const ValueKey('remote-restore-temporary')),
        findsOneWidget,
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('remote-restore-temporary')),
      );
      await tester.tap(find.byKey(const ValueKey('remote-restore-temporary')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('remote-recovery')));
      await tester.pumpAndSettle();
      final lookup = find.byKey(ValueKey('remote-lookup-${entry.requestId}'));
      final retry = find.byKey(ValueKey('remote-retry-${entry.requestId}'));
      expect(retry, findsNothing);
      await tester.tap(lookup);
      await tester.pumpAndSettle();
      expect(fixture.sent, hasLength(1));
      await tester.tap(retry);
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('remote-confirm-retry'));
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.enterText(
        find.byKey(const ValueKey('remote-retry-message')),
        '错误内容',
      );
      await tester.pump();
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.enterText(
        find.byKey(const ValueKey('remote-retry-message')),
        '仅此原消息',
      );
      await tester.pump();
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(fixture.sent, hasLength(2));
      expect(fixture.sent[0], fixture.sent[1]);
      expect(fixture.outbox.entries, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'committed cleanup failure retains pending metadata and prevents next message',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      await fixture.pair(tester);
      fixture.outbox.failRemove = true;
      await fixture.send(tester, '合成已确认');
      expect(fixture.sent, hasLength(1));
      expect(fixture.outbox.entries, hasLength(1));
      expect(find.textContaining('恢复记录尚未清理'), findsWidgets);
      await tester.enterText(find.byKey(const ValueKey('composer')), '禁止再次提交');
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('send')))
            .onPressed,
        isNull,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'inactive suspends actions; real background invalidates and clears transient credential',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      await fixture.pair(tester);
      await tester.enterText(find.byKey(const ValueKey('composer')), '暂停时不可发送');
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('composer')), findsOneWidget);
      expect(fixture.wire.closes, isEmpty);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('send')))
            .onPressed,
        isNull,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump(const Duration(milliseconds: 100));
      expect(fixture.wire.closes, hasLength(1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsNothing);
      expect(
        find.byKey(const ValueKey('remote-restore-temporary')),
        findsNothing,
      );
      expect(fixture.credentials.loads, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
