import 'package:axis_client/workbench.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Future<void> fixture(
  WidgetTester tester,
  Size size, {
  Future<bool> Function(String, String, String)? send,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: AxisWorkbench(
          data: {
            'projects': [
              {'id': 'p1', 'name': '产品练习'},
              {'id': 'p2', 'name': '知识整理'},
            ],
            'sessions': [
              {
                'id': 's1',
                'projectId': 'p1',
                'title': '第一条演练会话',
                'messageCount': 1,
                'pendingCount': 1,
              },
              {
                'id': 's2',
                'projectId': 'p1',
                'title': '验证小任务',
                'messageCount': 0,
                'pendingCount': 0,
              },
              {
                'id': 's3',
                'projectId': 'p2',
                'title': '文档计划',
                'messageCount': 0,
                'pendingCount': 0,
              },
            ],
            'selectedSessionId': 's1',
            'messages': [
              {'id': 'msg', 'body': '演练消息内容', 'role': 'assistant'},
            ],
            'actions': [
              {'id': 'a1', 'status': 'pending'},
            ],
          },
          english: false,
          fresh: true,
          busy: false,
          admin: true,
          deviceName: 'QA',
          host: 'http://127.0.0.1:9001',
          sequence: 1,
          notice: '',
          onSelect: (_) {},
          onCreateProject: (_, _) async => null,
          onCreateSession: (_, _, _) async => null,
          onSend: send ?? (_, _, _) async => true,
          onRequestApproval: (_, _) async => true,
          onRefresh: () {},
          onDeveloper: () {},
          approvalTile: (_) => const Text('演练审批证据'),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> shortcut(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'desktop panes are independently hideable and approvals stay visible by count',
    (tester) async {
      await fixture(tester, const Size(1250, 850));
      expect(find.text('审批与结果'), findsOneWidget);
      expect(find.text('审批 (1)'), findsOneWidget);
      await tester.tap(find.text('审批 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('审批与结果'), findsNothing);
      expect(find.text('审批 (1)'), findsOneWidget);
      expect(find.byKey(const ValueKey('composer')), findsOneWidget);
      await tester.tap(find.text('审批 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('演练审批证据'), findsOneWidget);
      await tester.tap(find.byTooltip('隐藏项目与会话'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('workspace-search')), findsNothing);
      await shortcut(tester, LogicalKeyboardKey.keyF);
      final field = find.byKey(const ValueKey('workspace-search'));
      expect(field, findsOneWidget);
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      await tester.enterText(field, '验证');
      await tester.pumpAndSettle();
      expect(find.text('验证小任务'), findsOneWidget);
      expect(find.text('知识整理'), findsNothing);
      expect(find.text('第一条演练会话'), findsOneWidget); // only chat header
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'copy requests exact displayed message; Cmd+Enter sends only focused composer once',
    (tester) async {
      final copied = <String>[];
      final sent = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await fixture(
        tester,
        const Size(1250, 850),
        send: (sid, text, key) async {
          sent.add('$sid:$text');
          return true;
        },
      );
      await tester.tap(find.byTooltip('复制消息'));
      await tester.pumpAndSettle();
      expect(copied, ['演练消息内容']);
      expect(sent, isEmpty);
      final field = find.byKey(const ValueKey('composer'));
      final sendButton = find.byKey(const ValueKey('send'));
      expect(tester.widget<FilledButton>(sendButton).onPressed, isNull);
      await tester.enterText(field, '快捷键演练');
      await tester.pump();
      expect(tester.widget<FilledButton>(sendButton).onPressed, isNotNull);
      await shortcut(tester, LogicalKeyboardKey.enter);
      expect(sent, ['s1:快捷键演练']);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'phone shows access to approval and composer remains reachable above keyboard',
    (tester) async {
      await fixture(tester, const Size(390, 844));
      expect(find.text('审批'), findsOneWidget);
      await tester.tap(find.text('审批'));
      await tester.pumpAndSettle();
      expect(find.text('演练审批证据'), findsOneWidget);
      await tester.tap(find.text('会话'));
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 420);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsOneWidget);
      expect(find.byKey(const ValueKey('send')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
