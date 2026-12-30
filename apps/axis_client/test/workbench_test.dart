import 'package:axis_client/axis_api.dart';
import 'package:axis_client/main.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

class WorkbenchFake extends AxisApi {
  WorkbenchFake(super.address);
  int seq = 1;
  String chosen = 'session1';
  final List<Json> msgs = [
    {'id': 'first', 'role': 'assistant', 'body': '你好！这是本地演练助手。'},
  ];
  final List<Json> cards = [];
  final List<Json> projs = [
    {'id': 'axis-demo', 'name': 'Axis · 本地演练'},
  ];
  final List<Json> sessions = [
    {
      'id': 'session1',
      'projectId': 'axis-demo',
      'title': '第一条演练会话',
      'messageCount': 1,
      'pendingCount': 0,
    },
  ];
  final List<String> requestKeys = [];
  bool failOnce = false;
  @override
  Future<Json> health() async => {
    'protocol': 1,
    'mode': 'local-demo-marker',
    'capabilities': ['workbench-v1'],
  };
  @override
  Future<Json> stateFor(String? id) async {
    if (id != null) chosen = id;
    sessions[0]['messageCount'] = msgs.length;
    sessions[0]['pendingCount'] = cards
        .where((x) => x['status'] == 'pending')
        .length;
    return {
      'device': {'id': 'fake', 'name': 'QA', 'role': 'admin'},
      'sequence': seq,
      'actions': List.of(cards),
      'events': [],
      'workbench': {
        'mode': 'scripted-demo',
        'modelCalls': 0,
        'projects': List.of(projs),
        'sessions': List.of(sessions),
        'selectedSessionId': chosen,
        'messages': List.of(msgs),
        'actions': List.of(cards),
      },
    };
  }

  @override
  Future<Json> state() => stateFor(null);
  @override
  Future<Json> devices() async => {'devices': []};
  @override
  Future<Json> sendMessage(String sid, String body, String key) async {
    requestKeys.add(key);
    if (failOnce) {
      failOnce = false;
      throw const AxisApiError(500, 'test', 'unknown');
    }
    msgs.add({'id': 'msg$seq', 'role': 'user', 'body': body});
    msgs.add({'id': 'reply$seq', 'role': 'assistant', 'body': '本地演练回执：已记录'});
    seq++;
    return {'sessionId': sid, 'messageId': 'message', 'replyId': 'reply'};
  }

  @override
  Future<Json> requestDemoApproval(String sid, String key) async {
    cards.add({
      'id': 'approval',
      'sessionId': sid,
      'title': '保存演练标记',
      'status': 'pending',
      'effectCount': 0,
      'revision': 1,
      'digest': '0' * 64,
    });
    msgs.add({'id': 'approval-note', 'role': 'system', 'body': '主机提出一项演练审批'});
    seq++;
    return {'sessionId': sid, 'actionId': 'approval'};
  }

  @override
  Future<Json> decide(Json action, String choice, String id) async {
    cards[0] = {
      ...cards[0],
      'status': choice == 'approve' ? 'succeeded' : 'rejected',
      'effectCount': choice == 'approve' ? 1 : 0,
    };
    msgs.add({
      'id': 'result',
      'role': 'system',
      'body': choice == 'approve' ? '演练审批已批准' : '演练审批已拒绝',
    });
    seq++;
    return cards[0];
  }

  @override
  Future<Json> createProject(String name, String key) async {
    projs.add({'id': 'p2', 'name': name});
    seq++;
    return {'projectId': 'p2'};
  }

  @override
  Future<Json> createSession(String projectId, String title, String key) async {
    sessions.add({
      'id': 's2',
      'projectId': projectId,
      'title': title,
      'messageCount': 0,
      'pendingCount': 0,
    });
    chosen = 's2';
    seq++;
    return {'sessionId': 's2'};
  }
}

Future<WorkbenchFake> connect(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final fake = WorkbenchFake('http://127.0.0.1:8788');
  await tester.pumpWidget(
    AxisApp(
      requireManagedHostProof: false,
      autoLaunchLocalHost: false,
      apiFactory: (_) => fake,
      useNativeCredential: false,
    ),
  );
  await tester.enterText(find.byType(TextField).at(1), 'fake-token');
  await tester.ensureVisible(find.widgetWithText(FilledButton, '连接'));
  await tester.tap(find.widgetWithText(FilledButton, '连接'));
  await tester.pumpAndSettle();
  expect(find.textContaining('已同步'), findsOneWidget);
  return fake;
}

void main() {
  testWidgets(
    'desktop project, conversation, send, scoped approval and developer tools',
    (tester) async {
      final fake = await connect(tester, const Size(1250, 900));
      expect(find.text('项目与会话'), findsOneWidget);
      expect(find.text('审批与结果'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('composer')), '桌面测试消息');
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('send')))
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.byKey(const ValueKey('send')));
      await tester.pumpAndSettle();
      expect(find.text('桌面测试消息'), findsOneWidget);
      expect(fake.msgs.length, 3);
      await tester.tap(find.text('创建审批'));
      await tester.pumpAndSettle();
      expect(find.text('保存本地标记'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '批准'));
      await tester.pumpAndSettle();
      expect(find.text('确认批准'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '确认'));
      await tester.pumpAndSettle();
      expect(find.text('已执行标记'), findsOneWidget);
      expect(fake.cards.single['effectCount'], 1);
      expect(find.text('连接与开发者工具'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('axis-workspace-bottom-settings')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-connection')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('axis-settings-developer')));
      await tester.pumpAndSettle();
      expect(find.text('创建标记 A/B'), findsOneWidget);
      expect(find.text('返回工作台'), findsOneWidget);
      await tester.tap(find.text('返回工作台'));
      await tester.pumpAndSettle();
      expect(find.text('项目与会话'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
  testWidgets('mobile tab navigation, uncertain request retries same key', (
    tester,
  ) async {
    final fake = await connect(tester, const Size(390, 844));
    expect(find.text('第一条会话'), findsOneWidget);
    fake.failOnce = true;
    await tester.enterText(find.byKey(const ValueKey('composer')), '重试消息');
    await tester.pump();
    expect(
      tester.widget<FilledButton>(find.byKey(const ValueKey('send'))).onPressed,
      isNotNull,
    );
    await tester.tap(find.byKey(const ValueKey('send')));
    await tester.pumpAndSettle();
    expect(find.text('重试原消息'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新主机'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('send')));
    await tester.pumpAndSettle();
    expect(fake.requestKeys.length, 2);
    expect(fake.requestKeys[0], fake.requestKeys[1]);
    expect(find.text('重试消息'), findsOneWidget);
    await tester.tap(find.text('项目').last);
    await tester.pumpAndSettle();
    expect(find.text('项目与会话'), findsOneWidget);
    await tester.tap(find.text('第一条会话'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('composer')), findsOneWidget);
    await tester.tap(find.text('审批').last);
    await tester.pumpAndSettle();
    expect(find.text('审批与结果'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  testWidgets('admin creates virtual project and selects a new conversation', (
    tester,
  ) async {
    final fake = await connect(tester, const Size(1250, 900));
    await tester.tap(find.byKey(const ValueKey('create-demo-project')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '产品演练');
    await tester.tap(find.widgetWithText(FilledButton, '创建'));
    await tester.pumpAndSettle();
    expect(fake.projs.length, 2);
    expect(find.text('产品演练'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('create-demo-session')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '新任务');
    await tester.tap(find.widgetWithText(FilledButton, '创建'));
    await tester.pumpAndSettle();
    expect(fake.sessions.length, 2);
    expect(fake.chosen, 's2');
    expect(find.text('新任务'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  testWidgets('mobile composer remains bounded with software keyboard', (
    tester,
  ) async {
    await connect(tester, const Size(390, 844));
    tester.view.viewInsets = const FakeViewPadding(bottom: 420);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('composer')), findsOneWidget);
    expect(find.byKey(const ValueKey('send')), findsOneWidget);
    expect(tester.takeException(), isNull);
    tester.view.resetViewInsets();
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
