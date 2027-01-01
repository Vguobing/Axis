import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/remote_axis_home.dart';
import 'package:axis_client/workbench.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:axis_client/remote_credentials.dart';
import 'package:axis_client/remote_outbox.dart';
import 'package:axis_client/remote_session.dart';
import 'package:axis_client/native_remote_wire.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'remote_session_test.dart' as f;

final _inviteText = jsonEncode(f.invitation.toJson());
final _captureKey = GlobalKey();
final _visualDir = Platform.environment['AXIS_REMOTE_HISTORY_QA_DIR'];
final _approvalVisualDir = Platform.environment['AXIS_PHONE_APPROVAL_QA_DIR'];
Future<void> _captureApproval(WidgetTester tester, String name) async {
  if (_approvalVisualDir == null) return;
  await tester.runAsync(() async {
    final boundary =
        _captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final directory = Directory(_approvalVisualDir!);
      await directory.create(recursive: true);
      await File('${directory.path}/$name.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<void> _capture(WidgetTester tester) async {
  if (_visualDir == null) return;
  await tester.runAsync(() async {
    final boundary =
        _captureKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final directory = Directory(_visualDir!);
      await directory.create(recursive: true);
      await File('${directory.path}/synthetic-iphone-history.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

final class _Credentials implements RemoteCredentialsStore {
  RemoteCredentialRecord? record;
  int loads = 0, saves = 0, forgets = 0;
  bool failSave = false;
  Object? loadError;
  @override
  Future<RemoteCredentialRecord?> load() async {
    loads++;
    if (loadError case final error?) throw error;
    return record;
  }

  @override
  Future<void> save(RemoteCredentialRecord record) async {
    saves++;
    if (failSave) throw const RemoteCredentialException('storage_denied');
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
  bool failRemove = false, failList = false;
  int puts = 0, lists = 0;
  Completer<void>? listGate;
  @override
  Future<List<RemoteOutboxEntry>> list(RemoteOutboxScope scope) async {
    lists++;
    await listGate?.future;
    if (failList) throw const RemoteOutboxException('outbox_storage');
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
  bool failNextMessage = false,
      failNextDecision = false,
      historyEnabled = false;
  final additionalActions = <Map<String, dynamic>>[];
  int historyCalls = 0;
  Completer<RemoteWireResponse>? historyGate;
  void prepareHistory({bool supported = true}) {
    historyEnabled = supported;
    messages.addAll([
      for (var i = 1; i <= 200; i++)
        {
          'seq': i,
          'id': 'history-$i',
          'sessionId': 'session-one',
          'role': 'assistant',
          'body': '合成消息 $i',
          'createdAt': f.clock,
          'actionId': null,
        },
    ]);
  }

  Map<String, dynamic> historyPage(int before, int limit) {
    final matching = messages.where((m) => (m['seq'] as int) < before).toList();
    final more = matching.length > limit;
    final page = more ? matching.sublist(matching.length - limit) : matching;
    return {
      'sessionId': 'session-one',
      'messages': page,
      'hasMore': more,
      'nextBeforeSeq': more ? page.first['seq'] : null,
    };
  }

  int sequence = 1;
  String selection = 'session-one';
  final action = <String, dynamic>{
    ...f.decisionReceipt(),
    'status': 'pending',
    'effectCount': 0,
    'decidedAt': null,
    'decidedBy': null,
  }..remove('replayed');
  Completer<RemoteWireResponse>? identityGate;
  final String deviceActor;
  String approvedDeviceName = 'Synthetic phone';
  _Fixture({this.deviceActor = f.actor}) {
    wire.onRequest = (call) {
      if (call.path == f.identityPath && identityGate != null) {
        return identityGate!.future;
      }
      if (call.path == f.pairPath) {
        final original = f.pairBody(id: deviceActor);
        final input =
            jsonDecode(utf8.decode(call.body!)) as Map<String, dynamic>;
        approvedDeviceName = input['name'] as String;
        return f.jsonReply(201, {
          ...original,
          'device': {...original['device'] as Map, 'name': input['name']},
        });
      }
      if (call.path == f.healthPath && historyEnabled) {
        return f.jsonReply(200, {
          'ok': true,
          'transport': 'synthetic-remote-tls-v1',
          'capabilities': ['history-v1'],
        });
      }
      if (call.path.startsWith('/api/sessions/session-one/history?')) {
        expect(historyEnabled, true);
        expect(call.method, 'GET');
        expect(call.bearer, f.token);
        expect(call.body, isNull);
        final params = Uri.parse(call.path).queryParameters;
        final before = int.parse(params['beforeSeq']!),
            limit = int.parse(params['limit']!);
        historyCalls++;
        return historyGate?.future ??
            f.jsonReply(200, historyPage(before, limit));
      }
      if (call.path.startsWith(f.statePath)) {
        final state = f.stateBody(id: deviceActor);
        (state['device'] as Map)['name'] = approvedDeviceName;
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
              'pendingCount': [
                action,
                ...additionalActions,
              ].where((a) => a['status'] == 'pending').length,
            },
            if (selection != 'session-one')
              {
                'id': selection,
                'projectId': 'project-one',
                'title': '其他会话',
                'updatedAt': f.clock,
                'messageCount': 0,
                'pendingCount': 0,
              },
          ],
          'selectedSessionId': selection,
          'messages': selection != 'session-one'
              ? []
              : List.of(
                  messages.length > 100
                      ? messages.sublist(messages.length - 100)
                      : messages,
                ),
          'actions': selection == 'session-one'
              ? [...additionalActions.map((a) => Map.of(a)), Map.of(action)]
              : [],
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
        if (failNextDecision) {
          failNextDecision = false;
          throw StateError('synthetic decision reply lost');
        }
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

  Future<void> pump(
    WidgetTester tester, {
    bool visual = false,
    bool approvalVisual = false,
    bool english = false,
    Size size = const Size(390, 844),
    Duration pollInterval = Duration.zero,
    int Function()? now,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ThemeData? theme;
    if ((visual && _visualDir != null) ||
        (approvalVisual && _approvalVisualDir != null)) {
      theme = AxisTheme.create(english ? Brightness.light : Brightness.dark);
      await tester.runAsync(() async {
        final fontFile = File('/System/Library/Fonts/STHeiti Medium.ttc');
        if (await fontFile.exists()) {
          final font = FontLoader('AxisMobileHistoryQA')
            ..addFont(fontFile.readAsBytes().then(ByteData.sublistView));
          await font.load();
          theme = theme!.copyWith(
            textTheme: theme!.textTheme.apply(
              fontFamily: 'AxisMobileHistoryQA',
            ),
          );
        }
        final icons = File(
          'build/macos/Build/Products/Debug/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
        );
        if (await icons.exists()) {
          final loader = FontLoader('MaterialIcons')
            ..addFont(icons.readAsBytes().then(ByteData.sublistView));
          await loader.load();
        }
      });
    }
    final app = MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: RemoteAxisHome(
        english: english,
        pollInterval: pollInterval,
        now: now ?? () => f.clock,
        credentialStore: credentials,
        outboxStore: outbox,
        sessionFactory: (scope) =>
            RemoteSession(scope: scope, wire: wire, now: now ?? () => f.clock),
      ),
    );
    await tester.pumpWidget(
      visual || approvalVisual
          ? RepaintBoundary(key: _captureKey, child: app)
          : app,
    );
    await tester.pumpAndSettle();
  }

  Future<void> openManual(WidgetTester tester) async {
    if (find
        .byKey(const ValueKey('remote-manual-invitation'))
        .evaluate()
        .isEmpty) {
      final route = find.byKey(const ValueKey('remote-journey-new'));
      await tester.ensureVisible(route);
      await tester.tap(route);
      await tester.pumpAndSettle();
    }
    if (find.byKey(const ValueKey('remote-invitation')).evaluate().isEmpty) {
      final paste = find.byKey(const ValueKey('remote-manual-invitation'));
      await tester.ensureVisible(paste);
      await tester.tap(paste);
      await tester.pumpAndSettle();
    }
  }

  Future<void> pair(
    WidgetTester tester, {
    bool remember = false,
    bool expectConnected = true,
  }) async {
    await openManual(tester);
    final input = find.byKey(const ValueKey('remote-invitation'));
    await tester.ensureVisible(input);
    await tester.enterText(input, _inviteText);
    await tester.pumpAndSettle();
    if (remember) {
      await tester.ensureVisible(find.byKey(const ValueKey('remote-remember')));
      await tester.tap(find.byKey(const ValueKey('remote-remember')));
      await tester.pumpAndSettle();
    }
    final pairButton = find.byKey(const ValueKey('remote-pair'));
    if (pairButton.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        pairButton,
        150,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await tester.ensureVisible(pairButton);
    await tester.pumpAndSettle();
    if (pairButton.hitTestable().evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        pairButton.hitTestable(),
        120,
        scrollable: find.byType(Scrollable).first,
      );
    }
    expect(pairButton.hitTestable(), findsOneWidget);
    await tester.tap(pairButton);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('composer')),
      expectConnected ? findsOneWidget : findsNothing,
    );
  }

  Future<void> send(WidgetTester tester, String body) async {
    await tester.enterText(find.byKey(const ValueKey('composer')), body);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('send')));
    await tester.pumpAndSettle();
  }
}

void main() {
  Map<String, dynamic> history(
    String id,
    String status,
    Object? effect,
    String title,
  ) => {
    ...f.decisionReceipt(),
    'id': id,
    'status': status,
    'effectCount': effect,
    'title': title,
  }..remove('replayed');

  testWidgets(
    'phone approval list prioritizes pending, keeps honest historical effects and read-only complete evidence',
    (tester) async {
      final fixture = _Fixture();
      fixture.additionalActions.addAll([
        history('approved-history', 'succeeded', 1, '已批准历史'),
        history('denied-history', 'rejected', 0, '已拒绝历史'),
        history('contradictory', 'succeeded', 0, '矛盾主机记录'),
      ]);
      await fixture.pump(tester);
      await fixture.pair(tester);
      await tester.tap(find.text('审批'));
      await tester.pumpAndSettle();
      final wb = tester.widget<AxisWorkbench>(find.byType(AxisWorkbench));
      expect((wb.data['actions'] as List).map((a) => a['id']).toList(), [
        'action-one',
        'approved-history',
        'denied-history',
        'contradictory',
      ]);
      expect(fixture.additionalActions.first['id'], 'approved-history');
      expect(find.text('待处理请求'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('remote-approve-action-one')),
        findsOneWidget,
      );
      final details = find.byKey(
        const ValueKey('remote-approval-details-approved-history'),
      );
      await tester.ensureVisible(details);
      await tester.tap(details);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('remote-approval-details')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-evidence-target')))
            .data,
        'approved-history',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-evidence-session')))
            .data,
        'session-one',
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey('remote-evidence-revision')),
            )
            .data,
        '1',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-evidence-digest')))
            .data,
        'c' * 64,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-evidence-count')))
            .data,
        '1',
      );
      expect(find.textContaining('主机已保存 1 条本地标记'), findsWidgets);
      expect(fixture.decisions, isEmpty);
      expect(fixture.outbox.puts, 0);
      await tester.tap(
        find.byKey(const ValueKey('remote-close-approval-details')),
      );
      await tester.pumpAndSettle();
      final contrad = find.byKey(
        const ValueKey('remote-approval-status-contradictory'),
      );
      if (contrad.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          contrad,
          200,
          scrollable: find.byType(Scrollable).first,
        );
      }
      expect(tester.widget<Text>(contrad).data, '结果待核实');
      expect(
        find.byKey(const ValueKey('remote-approve-contradictory')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'missing, contradictory, unsupported or too-long pending evidence blocks both decisions',
    (tester) async {
      final fixture = _Fixture();
      fixture.action.remove('effectCount');
      fixture.additionalActions.addAll([
        history('nonzero', 'pending', 1, '效果次数矛盾'),
        {
          ...history('unsupported', 'pending', 0, '请运行外部命令'),
          'kind': 'shell_command',
        },
        {...history('long', 'pending', 0, 'X' * 8193)},
      ]);
      await fixture.pump(tester);
      await fixture.pair(tester);
      await tester.tap(find.text('审批'));
      await tester.pumpAndSettle();
      for (final id in ['nonzero', 'unsupported', 'long', 'action-one']) {
        final approve = find.byKey(ValueKey('remote-approve-$id'));
        final reject = find.byKey(ValueKey('remote-reject-$id'));
        if (approve.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            approve,
            200,
            scrollable: find.byType(Scrollable).first,
          );
        }
        await tester.ensureVisible(approve);
        expect(tester.widget<FilledButton>(approve).onPressed, isNull);
        expect(tester.widget<OutlinedButton>(reject).onPressed, isNull);
        expect(
          tester
              .widget<Text>(find.byKey(ValueKey('remote-approval-status-$id')))
              .data,
          '证据待核实',
        );
        await tester.tap(approve);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('remote-decision-confirmation')),
          findsNothing,
        );
      }
      expect(fixture.decisions, isEmpty);
      expect(fixture.outbox.puts, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'host terminal snapshot with lost cleanup remains local original request, cannot reverse',
    (tester) async {
      final fixture = _Fixture();
      fixture.outbox.failRemove = true;
      await fixture.pump(tester);
      await fixture.pair(tester);
      await tester.tap(find.text('审批'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('remote-approve-action-one')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('remote-confirm-decision')));
      await tester.pumpAndSettle();
      expect(fixture.decisions, hasLength(1));
      expect(fixture.outbox.entries, hasLength(1));
      expect(fixture.action['status'], 'succeeded');
      expect(find.text('原请求待核实'), findsOneWidget);
      expect(find.text('等待确认'), findsOneWidget);
      expect(find.textContaining('不要重复提交或反向决定'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('remote-approve-action-one')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('remote-reject-action-one')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('remote-recovery')).hitTestable(),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('remote-recovery')));
      await tester.pumpAndSettle();
      expect(find.text('原请求记录'), findsOneWidget);
      expect(fixture.decisions, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'lost decision reply preserves exact original choice, query before explicitly retrying same key',
    (tester) async {
      final fixture = _Fixture();
      fixture.failNextDecision = true;
      await fixture.pump(tester);
      await fixture.pair(tester);
      await tester.tap(find.text('审批'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('remote-reject-action-one')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('remote-confirm-decision')));
      await tester.pumpAndSettle();
      expect(fixture.decisions, hasLength(1));
      final entry = fixture.outbox.entries.single;
      expect(
        find.byKey(const ValueKey('remote-restore-temporary')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('remote-restore-temporary')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('审批'));
      await tester.pumpAndSettle();
      expect(find.text('等待确认'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('remote-approve-action-one')),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('remote-recovery')));
      await tester.pumpAndSettle();
      final lookup = find.byKey(ValueKey('remote-lookup-${entry.requestId}'));
      final retry = find.byKey(ValueKey('remote-retry-${entry.requestId}'));
      expect(
        tester
            .widget<Text>(
              find.byKey(ValueKey('remote-original-digest-${entry.requestId}')),
            )
            .data,
        entry.digest,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(ValueKey('remote-original-target-${entry.requestId}')),
            )
            .data,
        contains(entry.target),
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(
                ValueKey('remote-original-revision-${entry.requestId}'),
              ),
            )
            .data,
        contains(entry.revision.toString()),
      );
      expect(retry, findsNothing);
      await tester.tap(lookup);
      await tester.pumpAndSettle();
      expect(fixture.decisions, hasLength(1));
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.textContaining('原选择：拒绝后'), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-evidence-digest')))
            .data,
        entry.digest,
      );
      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('remote-evidence-target')))
            .data,
        entry.target,
      );
      expect(fixture.decisions, hasLength(1));
      await tester.tap(find.byKey(const ValueKey('remote-confirm-retry')));
      await tester.pumpAndSettle();
      expect(fixture.decisions, hasLength(2));
      expect(fixture.decisions.first, fixture.decisions.last);
      expect(fixture.outbox.entries, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stale verified snapshot does not claim current executed result',
    (tester) async {
      final fixture = _Fixture();
      fixture.action['status'] = 'succeeded';
      fixture.action['effectCount'] = 1;
      await fixture.pump(tester);
      await fixture.pair(tester);
      await tester.tap(find.text('审批'));
      await tester.pumpAndSettle();
      expect(find.text('已批准'), findsOneWidget);
      fixture.action['title'] =
          123; // malformed new snapshot; old verified one retained, read-only.
      await tester.tap(find.byTooltip('刷新主机'));
      await tester.pumpAndSettle();
      expect(find.text('状态待核实'), findsOneWidget);
      expect(find.textContaining('上次：'), findsOneWidget);
      expect(
        tester
            .widget<Tooltip>(find.byKey(const ValueKey('remote-auth-expiry')))
            .message,
        '当前授权待核实',
      );
      expect(find.textContaining('上次主机记录：已批准'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('remote-approve-action-one')),
        findsNothing,
      );
      expect(fixture.decisions, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  for (final english in [false, true]) {
    testWidgets('normal phone approval journey english=$english', (
      tester,
    ) async {
      final fixture = _Fixture();
      fixture.action['title'] = english ? 'Confirm local marker' : '确认本地标记';
      fixture.action['description'] = english
          ? 'Record a single local marker after approval.'
          : '批准后保存一条本地标记。';
      fixture.additionalActions.addAll([
        history(
          'approved-history',
          'succeeded',
          1,
          english ? 'Previous marker' : '上次本地标记',
        ),
        history(
          'rejected-history',
          'rejected',
          0,
          english ? 'Prior rejection' : '已拒绝记录',
        ),
      ]);
      await fixture.pump(
        tester,
        english: english,
        approvalVisual: true,
        size: english ? const Size(320, 680) : const Size(390, 844),
      );
      await fixture.pair(tester);
      await tester.tap(find.text(english ? 'Approvals' : '审批'));
      await tester.pumpAndSettle();
      final prefix = english ? 'phone-320-en-light' : 'phone-390-zh-dark';
      await _captureApproval(tester, '$prefix-normal-list');
      final approve = find.byKey(const ValueKey('remote-approve-action-one'));
      await tester.ensureVisible(approve);
      await tester.tap(approve);
      await tester.pumpAndSettle();
      expect(fixture.decisions, isEmpty);
      await _captureApproval(tester, '$prefix-normal-confirm');
      final confirm = find.byKey(const ValueKey('remote-confirm-decision'));
      expect(confirm.hitTestable(), findsOneWidget);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(fixture.decisions.single['choice'], 'approve');
      await _captureApproval(tester, '$prefix-normal-history');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  }

  for (final english in [false, true]) {
    testWidgets(
      'phone approval visual and narrow full consent evidence english=$english',
      (tester) async {
        final fixture = _Fixture();
        final title = english ? 'Review harmless marker' : '核对本地标记';
        fixture.action['title'] =
            '$title 🧑‍💻 ${String.fromCharCode(0x202e)}${'X' * 300}';
        fixture.action['description'] =
            'Untrusted literal text: <script>no action</script> https://example.invalid ${'测试' * 500}';
        fixture.additionalActions.addAll([
          history(
            'approved-history',
            'succeeded',
            1,
            english ? 'Previous marker' : '上次本地标记',
          ),
          history(
            'rejected-history',
            'rejected',
            0,
            english ? 'Prior rejection' : '已拒绝记录',
          ),
        ]);
        await fixture.pump(
          tester,
          english: english,
          approvalVisual: true,
          size: english ? const Size(320, 680) : const Size(390, 844),
        );
        await fixture.pair(tester);
        await tester.tap(find.text(english ? 'Approvals' : '审批'));
        await tester.pumpAndSettle();
        final prefix = english ? 'phone-320-en-light' : 'phone-390-zh-dark';
        await _captureApproval(tester, '$prefix-approval-list');
        final approve = find.byKey(const ValueKey('remote-approve-action-one'));
        await tester.ensureVisible(approve);
        await tester.tap(approve);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('remote-decision-confirmation')),
          findsOneWidget,
        );
        final rawTitle = tester
            .widget<Text>(find.byKey(const ValueKey('remote-evidence-title')))
            .data!;
        expect(rawTitle, contains('🧑‍💻'));
        expect(rawTitle, contains('${String.fromCharCode(0x5c)}u202e'));
        expect(rawTitle, endsWith('X' * 300));
        final raw = tester
            .widget<Text>(
              find.byKey(const ValueKey('remote-evidence-description')),
            )
            .data!;
        expect(raw, endsWith('测试' * 500));
        expect(raw, contains('<script>no action</script>'));
        expect(
          tester
              .widget<Text>(
                find.byKey(const ValueKey('remote-evidence-digest')),
              )
              .data,
          'c' * 64,
        );
        expect(fixture.decisions, isEmpty);
        await _captureApproval(tester, '$prefix-confirm-scope');
        final digest = find.byKey(const ValueKey('remote-evidence-digest'));
        await tester.ensureVisible(digest);
        await tester.pumpAndSettle();
        expect(digest.hitTestable(), findsOneWidget);
        await _captureApproval(tester, '$prefix-confirm-binding');
        expect(
          find.byKey(const ValueKey('remote-confirm-decision')).hitTestable(),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(
          find.widgetWithText(TextButton, english ? 'Cancel' : '取消'),
        );
        await tester.pumpAndSettle();
        expect(fixture.decisions, isEmpty);
        final again = find.byKey(const ValueKey('remote-approve-action-one'));
        await tester.ensureVisible(again);
        await tester.tap(again);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('remote-confirm-decision')));
        await tester.pumpAndSettle();
        expect(fixture.decisions.single['choice'], 'approve');
        expect(fixture.outbox.entries, isEmpty);
        await _captureApproval(tester, '$prefix-approval-result');
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'restore and first-pair routes are explicit; draft and opt-in persist without reads, camera or pairing',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      final restore = find.byKey(const ValueKey('remote-journey-restore'));
      final first = find.byKey(const ValueKey('remote-journey-new'));
      final paste = find.byKey(const ValueKey('remote-manual-invitation'));
      final entry = find.byKey(const ValueKey('remote-invitation'));
      final remember = find.byKey(const ValueKey('remote-remember'));
      expect(
        find.byKey(const ValueKey('remote-restore-saved')).hitTestable(),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('remote-scan-qr')), findsNothing);
      expect(entry, findsNothing);
      expect(fixture.credentials.loads, 0);
      await tester.tap(first);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('remote-scan-qr')).hitTestable(),
        findsOneWidget,
      );
      expect(entry, findsNothing);
      expect(remember, findsNothing);
      expect(find.byKey(const ValueKey('remote-restore-saved')), findsNothing);
      await tester.tap(paste);
      await tester.pumpAndSettle();
      await tester.enterText(entry, _inviteText);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(remember).value, false);
      final destination = find.byKey(const ValueKey('remote-manual-endpoint'));
      expect(
        tester.widget<Text>(destination).data,
        contains(f.invitation.scope.endpoint),
      );
      expect(
        tester.widget<Text>(destination).data,
        isNot(contains(f.invitation.code)),
      );
      await tester.ensureVisible(remember);
      await tester.tap(remember);
      await tester.pumpAndSettle();
      await tester.ensureVisible(restore);
      await tester.tap(restore);
      await tester.pumpAndSettle();
      expect(entry, findsNothing);
      expect(
        find.byKey(const ValueKey('remote-restore-saved')).hitTestable(),
        findsOneWidget,
      );
      await tester.tap(first);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(entry).controller!.text, _inviteText);
      expect(tester.widget<TextField>(entry).obscureText, true);
      expect(tester.widget<CheckboxListTile>(remember).value, true);
      expect(
        fixture.credentials.loads +
            fixture.credentials.saves +
            fixture.credentials.forgets,
        0,
      );
      expect(fixture.wire.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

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
    'preflight deadline retains a live invitation for explicit retry only',
    (tester) async {
      final fixture = _Fixture();
      final original = fixture.wire.onRequest!;
      var identities = 0;
      fixture.wire.onRequest = (call) {
        if (call.path == f.identityPath && ++identities == 2) {
          throw const RemoteTransportException('deadline');
        }
        return original(call);
      };
      await fixture.pump(tester);
      await fixture.openManual(tester);
      final field = find.byKey(const ValueKey('remote-invitation'));
      final button = find.byKey(const ValueKey('remote-pair'));
      await tester.enterText(field, _inviteText);
      await tester.pumpAndSettle();
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(fixture.wire.calls.where((c) => c.path == f.pairPath), isEmpty);
      expect(tester.widget<TextField>(field).controller!.text, _inviteText);
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      await tester.ensureVisible(
        find.byKey(const ValueKey('remote-connection-notice')),
      );
      expect(find.textContaining('尚未发送配对请求：连接 Mac 失败或超时'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(fixture.wire.calls.where((c) => c.path == f.pairPath), isEmpty);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
      expect(find.byKey(const ValueKey('composer')), findsOneWidget);
    },
  );

  testWidgets('unknown pairing POST cannot reuse invitation or auto retry', (
    tester,
  ) async {
    final fixture = _Fixture();
    final original = fixture.wire.onRequest!;
    fixture.wire.onRequest = (call) {
      if (call.path == f.pairPath) {
        throw const RemoteTransportException('network_denied');
      }
      return original(call);
    };
    await fixture.pump(tester);
    await fixture.openManual(tester);
    final field = find.byKey(const ValueKey('remote-invitation'));
    final button = find.byKey(const ValueKey('remote-pair'));
    await tester.enterText(field, _inviteText);
    await tester.pumpAndSettle();
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(fixture.wire.calls.where((c) => c.path == f.pairPath), hasLength(1));
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    await tester.ensureVisible(
      find.byKey(const ValueKey('remote-connection-notice')),
    );
    expect(find.textContaining('配对结果尚未确认'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('remote-connection-notice')).hitTestable(),
      findsOneWidget,
    );
    final restore = find.byKey(const ValueKey('remote-journey-restore'));
    await tester.ensureVisible(restore);
    await tester.tap(restore);
    await tester.pumpAndSettle();
    expect(find.textContaining('配对结果尚未确认'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('remote-journey-new')));
    await tester.pumpAndSettle();
    expect(find.textContaining('配对结果尚未确认'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    await tester.pump(const Duration(seconds: 1));
    expect(fixture.wire.calls.where((c) => c.path == f.pairPath), hasLength(1));
  });

  testWidgets(
    'verified pairing followed by failed state read reports sync failure',
    (tester) async {
      final fixture = _Fixture();
      final original = fixture.wire.onRequest!;
      fixture.wire.onRequest = (call) {
        if (call.path == f.statePath) {
          throw const RemoteTransportException('deadline');
        }
        return original(call);
      };
      await fixture.pump(tester);
      await fixture.openManual(tester);
      final field = find.byKey(const ValueKey('remote-invitation'));
      final button = find.byKey(const ValueKey('remote-pair'));
      await tester.enterText(field, _inviteText);
      await tester.pumpAndSettle();
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
      expect(field, findsNothing);
      await tester.ensureVisible(
        find.byKey(const ValueKey('remote-connection-notice')),
      );
      expect(find.textContaining('Mac 已接受配对，但会话同步时网络中断'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('remote-restore-temporary')),
        findsOneWidget,
      );
      expect(fixture.credentials.saves, 0);
    },
  );

  testWidgets(
    '390px explicit pair defaults off, no stored credential read, send and reject use durable gate',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      expect(fixture.credentials.loads, 0);
      await fixture.openManual(tester);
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
      await tester.tap(find.byKey(const ValueKey('remote-confirm-decision')));
      await tester.pumpAndSettle();
      expect(fixture.decisions.single['choice'], 'reject');
      expect(fixture.outbox.entries, isEmpty);
      expect(find.text('已拒绝'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'idle polling never inserts busy or fake read-only UI; snapshot and outbox publish together',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester, pollInterval: const Duration(seconds: 3));
      await fixture.pair(tester);
      final composer = find.byKey(const ValueKey('composer'));
      final send = find.byKey(const ValueKey('send'));
      final workbench = find.byType(AxisWorkbench);
      await tester.enterText(composer, '原有草稿');
      await tester.pumpAndSettle();
      final before = tester.getRect(composer),
          beforeSend = tester.getRect(send);
      final lists = fixture.outbox.lists;
      final priorSeq = tester.widget<AxisWorkbench>(workbench).sequence;
      fixture.identityGate = Completer<RemoteWireResponse>();
      fixture.outbox.listGate = Completer<void>();
      fixture.sequence++;
      await tester.pump(const Duration(seconds: 3));
      expect(fixture.wire.calls.last.path, f.identityPath);
      void stable() {
        final w = tester.widget<AxisWorkbench>(workbench);
        expect(w.busy, isFalse);
        expect(w.fresh, isTrue);
        expect(w.mutationsAllowed, isTrue);
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.text('恢复记录未核实，暂时只读'), findsNothing);
        expect(tester.getRect(composer), before);
        expect(tester.getRect(send), beforeSend);
        expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
        expect(tester.widget<TextField>(composer).controller!.text, '原有草稿');
      }

      stable();
      expect(tester.widget<AxisWorkbench>(workbench).sequence, priorSeq);
      fixture.identityGate!.complete(f.jsonReply(200, f.identity()));
      fixture.identityGate = null;
      await tester.pump();
      expect(fixture.outbox.lists, lists + 1);
      stable();
      expect(tester.widget<AxisWorkbench>(workbench).sequence, priorSeq);
      fixture.outbox.listGate!.complete();
      fixture.outbox.listGate = null;
      await tester.pumpAndSettle();
      stable();
      expect(
        tester.widget<AxisWorkbench>(workbench).sequence,
        fixture.sequence,
      );
      expect(fixture.sent, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'explicit send during read poll waits then submits one original',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester, pollInterval: const Duration(seconds: 3));
      await fixture.pair(tester);
      final send = find.byKey(const ValueKey('send'));
      await tester.enterText(find.byKey(const ValueKey('composer')), '等待后发送');
      await tester.pumpAndSettle();
      fixture.identityGate = Completer<RemoteWireResponse>();
      await tester.pump(const Duration(seconds: 3));
      expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
      await tester.tap(send);
      await tester.pump();
      expect(fixture.sent, isEmpty);
      expect(fixture.outbox.puts, 0);
      final identity = fixture.identityGate!;
      fixture.identityGate = null;
      identity.complete(f.jsonReply(200, f.identity()));
      await tester.pumpAndSettle();
      expect(fixture.sent.single['body'], '等待后发送');
      expect(fixture.outbox.entries, isEmpty);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(fixture.sent, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'foreground receipt survives idle poll; actual recovery clears stale warning',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester, pollInterval: const Duration(seconds: 3));
      await fixture.pair(tester, remember: true);
      final workbench = find.byType(AxisWorkbench);
      expect(tester.widget<AxisWorkbench>(workbench).notice, contains('授权已保存'));
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(tester.widget<AxisWorkbench>(workbench).notice, contains('授权已保存'));
      fixture.outbox.failList = true;
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(
        tester.widget<AxisWorkbench>(workbench).notice,
        contains('恢复记录未核实'),
      );
      fixture.outbox.failList = false;
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(tester.widget<AxisWorkbench>(workbench).notice, isEmpty);
      expect(tester.widget<AxisWorkbench>(workbench).mutationsAllowed, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'inactive while queued for read cancels before dispatch and retains draft without uncertainty',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester, pollInterval: const Duration(seconds: 3));
      await fixture.pair(tester);
      final composer = find.byKey(const ValueKey('composer'));
      final send = find.byKey(const ValueKey('send'));
      await tester.enterText(composer, '未提交草稿');
      await tester.pumpAndSettle();
      fixture.identityGate = Completer<RemoteWireResponse>();
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(send);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      // Even an inactive/resumed transition before the poll completes must
      // not dispatch a previously queued mutation automatically on resume.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      fixture.identityGate!.complete(f.jsonReply(200, f.identity()));
      fixture.identityGate = null;
      await tester.pumpAndSettle();
      expect(fixture.sent, isEmpty);
      expect(fixture.outbox.puts, 0);
      expect(tester.widget<TextField>(composer).controller!.text, '未提交草稿');
      expect(find.textContaining('上次请求结果未知'), findsNothing);
      expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'queued send cannot dispatch when poll outbox verification fails',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester, pollInterval: const Duration(seconds: 3));
      await fixture.pair(tester);
      final send = find.byKey(const ValueKey('send'));
      final composer = find.byKey(const ValueKey('composer'));
      await tester.enterText(composer, '必须保留草稿');
      await tester.pumpAndSettle();
      fixture.outbox.listGate = Completer<void>();
      await tester.pump(const Duration(seconds: 3));
      expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
      await tester.tap(send);
      await tester.pump();
      expect(fixture.outbox.puts, 0);
      fixture.outbox.failList = true;
      fixture.outbox.listGate!.complete();
      fixture.outbox.listGate = null;
      await tester.pumpAndSettle();
      expect(fixture.sent, isEmpty);
      expect(fixture.outbox.puts, 0);
      expect(find.text('恢复记录未核实，暂时只读'), findsOneWidget);
      expect(tester.widget<FilledButton>(send).onPressed, isNull);
      expect(tester.widget<TextField>(composer).controller!.text, '必须保留草稿');
      fixture.outbox.failList = false;
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('恢复记录未核实，暂时只读'), findsNothing);
      expect(tester.widget<FilledButton>(send).onPressed, isNotNull);
      expect(fixture.sent, isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'queued send after changed selection does not dispatch another session',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester, pollInterval: const Duration(seconds: 3));
      await fixture.pair(tester);
      await tester.enterText(find.byKey(const ValueKey('composer')), '旧会话草稿');
      await tester.pumpAndSettle();
      fixture.identityGate = Completer<RemoteWireResponse>();
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.byKey(const ValueKey('send')));
      await tester.pump();
      fixture.selection = 'session-two';
      fixture.sequence++;
      fixture.identityGate!.complete(f.jsonReply(200, f.identity()));
      fixture.identityGate = null;
      await tester.pumpAndSettle();
      expect(fixture.sent, isEmpty);
      expect(fixture.outbox.puts, 0);
      expect(
        tester
            .widget<AxisWorkbench>(find.byType(AxisWorkbench))
            .data['selectedSessionId'],
        'session-two',
      );
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'confirmed decision waiting on poll is rejected if action changed',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester, pollInterval: const Duration(seconds: 3));
      await fixture.pair(tester);
      await tester.tap(find.text('审批'));
      await tester.pumpAndSettle();
      fixture.identityGate = Completer<RemoteWireResponse>();
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.widgetWithText(OutlinedButton, '拒绝'));
      await tester.pumpAndSettle();
      expect(find.text('确认拒绝'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('remote-confirm-decision')));
      await tester.pump(const Duration(milliseconds: 250));
      expect(fixture.decisions, isEmpty);
      fixture.action['revision'] = (fixture.action['revision'] as int) + 1;
      fixture.sequence++;
      fixture.identityGate!.complete(f.jsonReply(200, f.identity()));
      fixture.identityGate = null;
      await tester.pumpAndSettle();
      expect(fixture.decisions, isEmpty);
      expect(fixture.outbox.puts, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'failed poll verification closes session before queued send can dispatch',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester, pollInterval: const Duration(seconds: 3));
      await fixture.pair(tester);
      await tester.enterText(find.byKey(const ValueKey('composer')), '必须核实后发送');
      await tester.pumpAndSettle();
      fixture.identityGate = Completer<RemoteWireResponse>();
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.byKey(const ValueKey('send')));
      await tester.pump();
      fixture.identityGate!.completeError(
        const RemoteTransportException('identity_denied'),
      );
      fixture.identityGate = null;
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsNothing);
      expect(fixture.sent, isEmpty);
      expect(fixture.outbox.puts, 0);
      expect(fixture.wire.closes, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'regressing sequence in poll is not published or used by queued send',
    (tester) async {
      final fixture = _Fixture()..sequence = 2;
      await fixture.pump(tester, pollInterval: const Duration(seconds: 3));
      await fixture.pair(tester);
      final workbench = find.byType(AxisWorkbench);
      await tester.enterText(find.byKey(const ValueKey('composer')), '禁止使用旧序列');
      await tester.pumpAndSettle();
      fixture.identityGate = Completer<RemoteWireResponse>();
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.byKey(const ValueKey('send')));
      await tester.pump();
      fixture.sequence = 1;
      fixture.identityGate!.complete(f.jsonReply(200, f.identity()));
      fixture.identityGate = null;
      await tester.pumpAndSettle();
      final view = tester.widget<AxisWorkbench>(workbench);
      expect(view.sequence, 2);
      expect(view.fresh, isFalse);
      expect(view.mutationsAllowed, isFalse);
      expect(fixture.sent, isEmpty);
      expect(fixture.outbox.puts, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'queued send and poll are cancelled by background; late response never replays',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester, pollInterval: const Duration(seconds: 3));
      await fixture.pair(tester);
      await tester.enterText(find.byKey(const ValueKey('composer')), '不能延迟发送');
      await tester.pumpAndSettle();
      fixture.identityGate = Completer<RemoteWireResponse>();
      await tester.pump(const Duration(seconds: 3));
      await tester.tap(find.byKey(const ValueKey('send')));
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      fixture.identityGate!.complete(f.jsonReply(200, f.identity()));
      fixture.identityGate = null;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsNothing);
      expect(fixture.sent, isEmpty);
      expect(fixture.outbox.puts, 0);
      expect(fixture.wire.closes, hasLength(1));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'reopen prioritizes saved authorization without reading it automatically',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      await fixture.pair(tester, remember: true);
      expect(fixture.credentials.saves, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await fixture.pump(tester);
      final saved = find.byKey(const ValueKey('remote-restore-saved'));
      expect(saved.hitTestable(), findsOneWidget);
      expect(find.byKey(const ValueKey('remote-scan-qr')), findsNothing);
      expect(
        find.byKey(const ValueKey('remote-journey-new')).hitTestable(),
        findsOneWidget,
      );
      expect(fixture.credentials.loads, 0);
      await tester.tap(saved);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsOneWidget);
      expect(fixture.credentials.loads, 1);
      expect(fixture.credentials.saves, 1);
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
      expect(fixture.credentials.forgets, 0);
    },
  );

  testWidgets(
    'saved-authorization local errors stay categorized, visible, and never pair or clear storage',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      final saved = find.byKey(const ValueKey('remote-restore-saved'));
      final notice = find.byKey(const ValueKey('remote-connection-notice'));
      final cases = {
        'expired': '已过期',
        'locked': '钥匙串当前被锁定',
        'conflict': '记录发生冲突',
        'corrupt': '记录格式或安全属性',
        'unavailable': '钥匙串暂不可用',
        'storage_denied': '钥匙串读取失败',
      };
      for (final entry in cases.entries) {
        fixture.credentials.loadError = RemoteCredentialException(entry.key);
        await tester.tap(saved);
        await tester.pumpAndSettle();
        expect(notice.hitTestable(), findsOneWidget);
        expect(tester.widget<Text>(notice).data, contains(entry.value));
        if (entry.key == 'expired') {
          final text = tester.widget<Text>(notice).data;
          expect(text, contains('旧版授权无法续期'));
          expect(text, contains('Mac「手机与设备」检查旧设备并发起一次新授权'));
          expect(text, contains('不必反复扫码或删除旧记录'));
        }
        expect(fixture.wire.calls, isEmpty);
        expect(fixture.credentials.forgets, 0);
        expect(fixture.credentials.saves, 0);
      }
      fixture.credentials.loadError = null;
      await tester.tap(saved);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(notice).data, contains('没有已保存授权'));
      expect(fixture.credentials.loads, cases.length + 1);
      expect(fixture.wire.calls, isEmpty);
      fixture.credentials.loadError = const RemoteCredentialException(
        'corrupt',
        stage: 'metadata_profile',
      );
      await tester.tap(saved);
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(notice).data,
        contains('诊断阶段：metadata_profile'),
      );
      fixture.credentials.loadError = RemoteCredentialException(
        'corrupt',
        stage: f.token,
      );
      await tester.tap(saved);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(notice).data, isNot(contains(f.token)));
      expect(fixture.wire.calls, isEmpty);
    },
  );

  testWidgets(
    'saved restore preflight failure and bearer rejection do not send pair or replace stored record',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      await fixture.pair(tester, remember: true);
      final retained = fixture.credentials.record;
      await tester.tap(find.byKey(const ValueKey('remote-disconnect')));
      await tester.pumpAndSettle();
      final original = fixture.wire.onRequest!;
      final saved = find.byKey(const ValueKey('remote-restore-saved'));
      final notice = find.byKey(const ValueKey('remote-connection-notice'));
      fixture.wire.onRequest = (call) => call.path == f.identityPath
          ? throw const RemoteTransportException('trust_denied')
          : original(call);
      final before = fixture.wire.calls.length;
      await tester.tap(saved);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(notice).data, contains('无法验证 Mac 的加密身份'));
      expect(
        fixture.wire.calls.skip(before).every((c) => c.bearer == null),
        isTrue,
      );
      fixture.wire.onRequest = (call) => call.path.startsWith(f.statePath)
          ? f.jsonReply(401, {'error': 'unauthorized'})
          : original(call);
      await tester.tap(saved);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(notice).data, contains('Mac 拒绝原授权'));
      expect(fixture.credentials.record, retained);
      expect(fixture.credentials.forgets, 0);
      expect(fixture.credentials.saves, 1);
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'native model label is editable, sent only on explicit new pairing, and never loads credentials',
    (tester) async {
      const channel = MethodChannel('axis/remote-credentials');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return 'iPhone 15 Pro Max';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final fixture = _Fixture();
      await fixture.pump(tester);
      await fixture.openManual(tester);
      final name = find.byKey(const ValueKey('remote-device-name'));
      await tester.ensureVisible(name);
      expect(
        tester.widget<TextField>(name).controller!.text,
        'iPhone 15 Pro Max',
      );
      expect(calls.single.method, 'modelLabel');
      expect(calls.single.arguments, isNull);
      expect(fixture.credentials.loads, 0);
      expect(fixture.wire.calls, isEmpty);
      await fixture.pair(tester);
      final pair = fixture.wire.calls.where((c) => c.path == f.pairPath).single;
      expect(
        (jsonDecode(utf8.decode(pair.body!)) as Map)['name'],
        'iPhone 15 Pro Max',
      );
      expect(fixture.credentials.saves, 0);
      expect(find.text('iPhone 15 Pro Max'), findsOneWidget);
      expect(
        tester
            .widget<Tooltip>(find.byKey(const ValueKey('remote-auth-expiry')))
            .message,
        startsWith('到期于 '),
      );
      final ending = tester
          .widget<Text>(find.byKey(const ValueKey('remote-auth-ending')))
          .data!;
      expect(
        ending,
        contains('授权尾号 …${f.actor.substring(f.actor.length - 6)}'),
      );
      expect(ending, isNot(contains(f.actor)));
      expect(ending, isNot(contains(f.token)));
      expect(
        find.byKey(const ValueKey('remote-auth-ending')).hitTestable(),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'verified host label and local expiry survive explicit saved restore at narrow width',
    (tester) async {
      final fixture = _Fixture(
        deviceActor: 'remote-11234567-89ab-4cde-8fab-012345679abc',
      );
      await fixture.pump(tester, size: const Size(320, 844));
      await fixture.pair(tester, remember: true);
      await tester.tap(find.byKey(const ValueKey('remote-disconnect')));
      await tester.pumpAndSettle();
      fixture.approvedDeviceName = 'iPhone 15 Pro Max';
      final saved = find.byKey(const ValueKey('remote-restore-saved'));
      await tester.ensureVisible(saved);
      await tester.tap(saved);
      await tester.pumpAndSettle();
      expect(find.text('iPhone 15 Pro Max'), findsOneWidget);
      expect(find.text('授权尾号 …679abc'), findsOneWidget);
      expect(
        tester
            .widget<Tooltip>(find.byKey(const ValueKey('remote-auth-expiry')))
            .message,
        startsWith('到期于 '),
      );
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'host-approved unusual formatting is not rendered as another authorization',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester, size: const Size(320, 844), english: true);
      await fixture.pair(tester, remember: true);
      await tester.tap(find.byKey(const ValueKey('remote-disconnect')));
      await tester.pumpAndSettle();
      fixture.approvedDeviceName = 'Phone\u202eOther';
      final saved = find.byKey(const ValueKey('remote-restore-saved'));
      await tester.ensureVisible(saved);
      await tester.tap(saved);
      await tester.pumpAndSettle();
      expect(
        find.text('Name contains non-displayable characters'),
        findsOneWidget,
      );
      expect(find.text('Phone\u202eOther'), findsNothing);
      expect(find.text('Auth ending …6789ab'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'long verified Unicode label remains available without overflow or identity merging',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester, size: const Size(320, 680));
      await fixture.pair(tester, remember: true);
      await tester.tap(find.byKey(const ValueKey('remote-disconnect')));
      await tester.pumpAndSettle();
      final label = '工作手机${'🧪' * 30}';
      fixture.approvedDeviceName = label;
      final saved = find.byKey(const ValueKey('remote-restore-saved'));
      await tester.ensureVisible(saved);
      await tester.tap(saved);
      await tester.pumpAndSettle();
      expect(find.text(label), findsOneWidget);
      expect(find.byTooltip('Mac 核准的授权名称：$label'), findsOneWidget);
      expect(find.text('授权尾号 …6789ab'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'late native model result never overwrites manually edited label',
    (tester) async {
      const channel = MethodChannel('axis/remote-credentials');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final gate = Completer<String>();
      messenger.setMockMethodCallHandler(channel, (_) => gate.future);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final fixture = _Fixture();
      await fixture.pump(tester);
      await fixture.openManual(tester);
      final name = find.byKey(const ValueKey('remote-device-name'));
      await tester.ensureVisible(name);
      await tester.enterText(name, '工作手机');
      await tester.pump();
      gate.complete('iPhone 15 Pro Max');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(name).controller!.text, '工作手机');
      expect(fixture.credentials.loads, 0);
      expect(fixture.wire.calls, isEmpty);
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

  for (final code in ['network_denied', 'deadline']) {
    testWidgets(
      'accepted pairing then $code offers explicit same-receipt reconnect without another pair or save',
      (tester) async {
        final fixture = _Fixture();
        await fixture.pump(tester);
        final original = fixture.wire.onRequest!;
        fixture.wire.onRequest = (call) => call.path.startsWith(f.statePath)
            ? throw RemoteTransportException(code)
            : original(call);
        await fixture.pair(tester, remember: true, expectConnected: false);
        final reconnect = find.byKey(
          const ValueKey('remote-restore-temporary'),
        );
        expect(reconnect, findsOneWidget);
        expect(find.textContaining('本次授权尚未保存'), findsOneWidget);
        expect(fixture.credentials.saves, 0);
        expect(fixture.credentials.loads, 0);
        expect(fixture.credentials.forgets, 0);
        expect(
          fixture.wire.calls.where((c) => c.path == f.pairPath),
          hasLength(1),
        );
        final count = fixture.wire.calls.length;
        fixture.wire.onRequest = original;
        await tester.pump(const Duration(seconds: 8));
        expect(fixture.wire.calls.length, count);
        await tester.ensureVisible(reconnect);
        await tester.tap(reconnect);
        await tester.tap(reconnect);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('composer')), findsOneWidget);
        final resumed = fixture.wire.calls.skip(count).toList();
        expect(resumed, isNotEmpty);
        expect(resumed.every((c) => c.method == 'GET'), isTrue);
        expect(
          resumed.where((c) => c.path.startsWith(f.statePath)).single.bearer,
          f.token,
        );
        expect(fixture.credentials.saves, 0);
        expect(fixture.credentials.loads, 0);
        expect(fixture.credentials.forgets, 0);
      },
    );
  }

  for (final code in [
    'trust_denied',
    'actor_denied',
    'rejected',
    'unexpected',
    'request_denied',
    'cancelled',
    'busy',
  ]) {
    testWidgets(
      'accepted pairing then $code does not offer temporary reconnect',
      (tester) async {
        final fixture = _Fixture();
        await fixture.pump(tester);
        final original = fixture.wire.onRequest!;
        fixture.wire.onRequest = (call) {
          if (!call.path.startsWith(f.statePath)) return original(call);
          if (code == 'rejected') {
            return f.jsonReply(401, {'error': 'unauthorized'});
          }
          if (code == 'unexpected') throw StateError('synthetic unexpected');
          throw RemoteTransportException(code);
        };
        await fixture.pair(tester, remember: true, expectConnected: false);
        expect(
          find.byKey(const ValueKey('remote-restore-temporary')),
          findsNothing,
        );
        expect(find.textContaining('不要重复原邀请'), findsOneWidget);
        expect(fixture.credentials.saves, 0);
        expect(fixture.credentials.forgets, 0);
        expect(
          fixture.wire.calls.where((c) => c.path == f.pairPath),
          hasLength(1),
        );
      },
    );
  }

  testWidgets(
    'temporary expiry timer removes visible action without user input or network',
    (tester) async {
      final fixture = _Fixture();
      var now = f.clock;
      await fixture.pump(tester, now: () => now);
      final original = fixture.wire.onRequest!;
      fixture.wire.onRequest = (call) => call.path.startsWith(f.statePath)
          ? throw const RemoteTransportException('deadline')
          : original(call);
      await fixture.pair(tester, expectConnected: false);
      final reconnect = find.byKey(const ValueKey('remote-restore-temporary'));
      expect(reconnect, findsOneWidget);
      final count = fixture.wire.calls.length;
      now += 86400000;
      await tester.pump(const Duration(days: 1));
      await tester.pumpAndSettle();
      expect(reconnect, findsNothing);
      expect(find.textContaining('旧版授权已过期'), findsOneWidget);
      expect(fixture.wire.calls.length, count);
      expect(fixture.credentials.saves, 0);
      expect(fixture.credentials.forgets, 0);
    },
  );

  testWidgets(
    'verified connected session expires itself without polling or credential storage',
    (tester) async {
      final fixture = _Fixture();
      var now = f.clock;
      await fixture.pump(tester, now: () => now);
      await fixture.pair(tester);
      final count = fixture.wire.calls.length;
      now += 86400000;
      await tester.pump(const Duration(days: 1));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsNothing);
      expect(find.byKey(const ValueKey('remote-auth-expiry')), findsNothing);
      expect(
        find.byKey(const ValueKey('remote-approved-device-name')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('remote-restore-temporary')),
        findsNothing,
      );
      expect(find.textContaining('旧版授权已过期'), findsOneWidget);
      expect(fixture.wire.calls.length, count);
      expect(fixture.wire.closes, hasLength(1));
      expect(fixture.credentials.saves, 0);
      expect(fixture.credentials.forgets, 0);
    },
  );

  testWidgets(
    'old temporary expiry timer after background cannot overwrite disconnect feedback',
    (tester) async {
      final fixture = _Fixture();
      var now = f.clock;
      await fixture.pump(tester, now: () => now);
      final original = fixture.wire.onRequest!;
      fixture.wire.onRequest = (call) => call.path.startsWith(f.statePath)
          ? throw const RemoteTransportException('deadline')
          : original(call);
      await fixture.pair(tester, expectConnected: false);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      final count = fixture.wire.calls.length;
      now += 86400000;
      await tester.pump(const Duration(days: 1));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('remote-restore-temporary')),
        findsNothing,
      );
      expect(find.textContaining('离开应用后已断开'), findsOneWidget);
      expect(find.textContaining('旧版授权已过期'), findsNothing);
      expect(fixture.wire.calls.length, count);
    },
  );

  testWidgets(
    'expiry timer closes an in-flight exact restore and late success cannot revive it',
    (tester) async {
      final fixture = _Fixture();
      var now = f.clock;
      await fixture.pump(tester, now: () => now);
      final original = fixture.wire.onRequest!;
      fixture.wire.onRequest = (call) => call.path.startsWith(f.statePath)
          ? throw const RemoteTransportException('deadline')
          : original(call);
      await fixture.pair(tester, expectConnected: false);
      now += 86400000 - 1000;
      await tester.pump(const Duration(milliseconds: 86400000 - 1000));
      final reconnect = find.byKey(const ValueKey('remote-restore-temporary'));
      final gate = Completer<RemoteWireResponse>();
      fixture.wire.onRequest = (call) =>
          call.path.startsWith(f.statePath) ? gate.future : original(call);
      await tester.ensureVisible(reconnect);
      await tester.tap(reconnect);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        fixture.wire.calls.where((c) => c.path.startsWith(f.statePath)),
        hasLength(2),
      );
      now += 1000;
      await tester.pump(const Duration(seconds: 1));
      gate.complete(f.jsonReply(200, f.stateBody()));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsNothing);
      expect(reconnect, findsNothing);
      expect(find.textContaining('旧版授权已过期'), findsOneWidget);
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
      expect(fixture.credentials.saves, 0);
      expect(fixture.credentials.forgets, 0);
    },
  );

  testWidgets(
    'unclassified explicit restore error destroys temporary receipt rather than keeping it',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      final original = fixture.wire.onRequest!;
      fixture.wire.onRequest = (call) => call.path.startsWith(f.statePath)
          ? throw const RemoteTransportException('deadline')
          : original(call);
      await fixture.pair(tester, expectConnected: false);
      final reconnect = find.byKey(const ValueKey('remote-restore-temporary'));
      fixture.wire.onRequest = (call) => call.path.startsWith(f.statePath)
          ? throw StateError('synthetic unknown failure')
          : original(call);
      await tester.ensureVisible(reconnect);
      await tester.tap(reconnect);
      await tester.pumpAndSettle();
      expect(reconnect, findsNothing);
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
      expect(fixture.credentials.saves, 0);
      expect(fixture.credentials.forgets, 0);
    },
  );

  testWidgets(
    'expired temporary receipt cannot use even a stale visible reconnect button',
    (tester) async {
      final fixture = _Fixture();
      var now = f.clock;
      await fixture.pump(tester, now: () => now);
      final original = fixture.wire.onRequest!;
      fixture.wire.onRequest = (call) => call.path.startsWith(f.statePath)
          ? throw const RemoteTransportException('deadline')
          : original(call);
      await fixture.pair(tester, expectConnected: false);
      final reconnect = find.byKey(const ValueKey('remote-restore-temporary'));
      await tester.ensureVisible(reconnect);
      final count = fixture.wire.calls.length;
      now += 86400000;
      // Do not rebuild first; test the action's own lifetime guard.
      await tester.tap(reconnect);
      await tester.pumpAndSettle();
      expect(reconnect, findsNothing);
      expect(find.textContaining('旧版授权已过期'), findsOneWidget);
      expect(fixture.wire.calls.length, count);
      expect(fixture.credentials.saves, 0);
      expect(fixture.credentials.forgets, 0);
    },
  );

  testWidgets(
    'temporary recovery rejected by Mac clears memory and does not retry',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      final original = fixture.wire.onRequest!;
      fixture.wire.onRequest = (call) => call.path.startsWith(f.statePath)
          ? throw const RemoteTransportException('deadline')
          : original(call);
      await fixture.pair(tester, expectConnected: false);
      final reconnect = find.byKey(const ValueKey('remote-restore-temporary'));
      fixture.wire.onRequest = (call) => call.path.startsWith(f.statePath)
          ? f.jsonReply(401, {'error': 'unauthorized'})
          : original(call);
      await tester.ensureVisible(reconnect);
      await tester.tap(reconnect);
      await tester.pumpAndSettle();
      expect(reconnect, findsNothing);
      expect(find.textContaining('Mac 拒绝原授权'), findsOneWidget);
      expect(fixture.credentials.saves, 0);
      expect(fixture.credentials.forgets, 0);
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'late initial state failure after real background cannot revive the temporary receipt',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      final original = fixture.wire.onRequest!;
      final gate = Completer<RemoteWireResponse>();
      fixture.wire.onRequest = (call) =>
          call.path.startsWith(f.statePath) ? gate.future : original(call);
      await fixture.openManual(tester);
      await tester.enterText(
        find.byKey(const ValueKey('remote-invitation')),
        _inviteText,
      );
      await tester.pumpAndSettle();
      final pair = find.byKey(const ValueKey('remote-pair'));
      await tester.ensureVisible(pair);
      await tester.tap(pair);
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
      expect(
        fixture.wire.calls.where((c) => c.path.startsWith(f.statePath)),
        hasLength(1),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump(const Duration(milliseconds: 100));
      gate.completeError(const RemoteTransportException('network_denied'));
      await tester.pump(const Duration(milliseconds: 100));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('remote-restore-temporary')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('composer')), findsNothing);
      expect(fixture.credentials.loads, 0);
      expect(fixture.credentials.saves, 0);
      expect(fixture.credentials.forgets, 0);
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'pair accepted but uncertain credential save offers exact temporary reconnect, without re-pair or re-save',
    (tester) async {
      final fixture = _Fixture();
      fixture.credentials.failSave = true;
      await fixture.pump(tester);
      await fixture.openManual(tester);
      await tester.enterText(
        find.byKey(const ValueKey('remote-invitation')),
        _inviteText,
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('remote-remember')));
      await tester.tap(find.byKey(const ValueKey('remote-remember')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('remote-pair')));
      await tester.tap(find.byKey(const ValueKey('remote-pair')));
      await tester.pumpAndSettle();
      expect(fixture.credentials.saves, 1);
      expect(fixture.credentials.forgets, 0);
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
      expect(find.textContaining('Mac 已接受配对'), findsOneWidget);
      expect(find.textContaining('不需要再次扫码'), findsOneWidget);
      final reconnect = find.byKey(const ValueKey('remote-restore-temporary'));
      expect(reconnect, findsOneWidget);
      await tester.ensureVisible(reconnect);
      await tester.tap(reconnect);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsOneWidget);
      expect(fixture.credentials.saves, 1);
      expect(fixture.credentials.loads, 0);
      expect(fixture.credentials.forgets, 0);
      expect(
        fixture.wire.calls.where((c) => c.path == f.pairPath),
        hasLength(1),
      );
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

  testWidgets(
    '390px real RemoteAxisHome history paginates without creating outbox and preserves the visible message',
    (tester) async {
      final fixture = _Fixture()..prepareHistory();
      await fixture.pump(tester, visual: true);
      await fixture.pair(tester);
      final button = find.byKey(const ValueKey('load-older-history'));
      expect(button, findsOneWidget);
      expect(find.textContaining('100 / 200'), findsOneWidget);
      final scroll = tester
          .widget<CustomScrollView>(
            find.byKey(const PageStorageKey('axis-chat-scroll-session-one')),
          )
          .controller!;
      scroll.jumpTo(0);
      await tester.pumpAndSettle();
      final first = find.byKey(const ValueKey('axis-message-history-101'));
      final y = tester.getTopLeft(first).dy;
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(fixture.historyCalls, 1);
      expect(fixture.outbox.puts, 0);
      expect(fixture.sent, isEmpty);
      expect(fixture.decisions, isEmpty);
      expect(find.textContaining('150 / 200'), findsOneWidget);
      expect(scroll.position.pixels, closeTo(0, 1));
      expect(tester.getTopLeft(first).dy, closeTo(y, 1));
      await _capture(tester);
      expect(
        fixture.wire.calls.where((c) => c.path == f.healthPath),
        hasLength(1),
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(fixture.historyCalls, 2);
      expect(find.textContaining('200 / 200'), findsOneWidget);
      expect(button, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'old mobile host retains truthful old-history label and no query',
    (tester) async {
      final fixture = _Fixture()..prepareHistory(supported: false);
      await fixture.pump(tester);
      await fixture.pair(tester);
      expect(find.byKey(const ValueKey('load-older-history')), findsNothing);
      expect(find.textContaining('历史保存在主机'), findsOneWidget);
      expect(fixture.historyCalls, 0);
      expect(
        fixture.wire.calls.where((c) => c.path == f.healthPath),
        hasLength(1),
      );
    },
  );

  testWidgets(
    'inflight history entering background is discarded, not retried or persisted',
    (tester) async {
      final fixture = _Fixture()..prepareHistory();
      fixture.historyGate = Completer<RemoteWireResponse>();
      await fixture.pump(tester);
      await fixture.pair(tester);
      await tester.tap(find.byKey(const ValueKey('load-older-history')));
      await tester.pump(const Duration(milliseconds: 100));
      expect(fixture.historyCalls, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump(const Duration(milliseconds: 100));
      fixture.historyGate!.complete(
        f.jsonReply(200, fixture.historyPage(101, 50)),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsNothing);
      expect(fixture.historyCalls, 1);
      expect(fixture.outbox.puts, 0);
      expect(fixture.wire.closes, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );
}
