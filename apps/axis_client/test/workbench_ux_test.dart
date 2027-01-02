import 'dart:async';
import 'dart:ui' show PointerDeviceKind, SemanticsAction;

import 'package:axis_client/workbench.dart';
import 'package:axis_client/preferences.dart';
import 'package:axis_client/workspace_settings.dart';
import 'package:axis_client/workspace_layout.dart';
import 'package:axis_client/mutation_recovery.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Future<void> fixture(
  WidgetTester tester,
  Size size, {
  SendMessage? send,
  CreateProject? createProject,
  CreateSession? createSession,
  DemoApproval? approve,
  ValueChanged<String>? select,
  VoidCallback? developer,
  VoidCallback? remoteDevices,
  bool showDeveloperTools = true,
  bool admin = true,
  ValueNotifier<String>? selectedSession,
  WorkspaceLayoutStore? layoutStore,
  List<Map<String, dynamic>>? messages,
  List<Map<String, dynamic>>? actions,
  Widget Function(Map<String, dynamic>)? approvalTile,
  String? firstProjectName,
  String? firstSessionTitle,
  Set<String> unconfirmedDecisionIds = const {},
  bool english = false,
  bool integratedMacChrome = false,
  bool fresh = true,
  VoidCallback? recoverHost,
  VoidCallback? preferences,
  double? allocatedWidth,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final settings = WorkspaceSettingsController();
  addTearDown(settings.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ListenableBuilder(
          listenable: selectedSession ?? ValueNotifier<String>('s1'),
          builder: (context, _) {
            final workbench = AxisWorkbench(
              data: {
                'projects': [
                  {'id': 'p1', 'name': firstProjectName ?? '产品练习'},
                  {'id': 'p2', 'name': '知识整理'},
                ],
                'sessions': [
                  {
                    'id': 's1',
                    'projectId': 'p1',
                    'title': firstSessionTitle ?? '第一条演练会话',
                    'messageCount': messages?.length ?? 1,
                    'pendingCount':
                        actions
                            ?.where((a) => a['status'] == 'pending')
                            .length ??
                        1,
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
                'selectedSessionId': selectedSession?.value ?? 's1',
                'messages':
                    messages ??
                    [
                      {'id': 'msg', 'body': '演练消息内容', 'role': 'assistant'},
                    ],
                'actions':
                    actions ??
                    [
                      {'id': 'a1', 'status': 'pending'},
                    ],
              },
              english: english,
              unconfirmedDecisionIds: unconfirmedDecisionIds,
              layoutStore: layoutStore,
              fresh: fresh,
              integratedMacChrome: integratedMacChrome,
              onRecoverHost: recoverHost,
              workspaceSettings: settings,
              onPreferences:
                  preferences ??
                  () async {
                    final launch = await showDialog<WorkspaceSettingsLaunch>(
                      context: context,
                      builder: (_) => AxisPreferences(
                        english: english,
                        mode: ThemeMode.dark,
                        onLanguage: (_) {},
                        onTheme: (_) {},
                        isMac: integratedMacChrome || size.width >= 720,
                        workspaceSettings: settings,
                      ),
                    );
                    if (launch != null) settings.launch(launch);
                  },
              busy: false,
              admin: admin,
              showDeveloperTools: showDeveloperTools,
              onRemoteDevices: remoteDevices,
              deviceName: 'QA',
              host: 'http://127.0.0.1:9001',
              sequence: 1,
              notice: '',
              onSelect: select ?? (_) {},
              onCreateProject:
                  createProject ??
                  (_, _) async => const MutationOutcome.unknown(),
              onCreateSession:
                  createSession ??
                  (_, _, _) async => const MutationOutcome.unknown(),
              onSend:
                  send ??
                  (_, _, _) async => const MutationOutcome.confirmed(true),
              onRequestApproval:
                  approve ??
                  (_, _) async => const MutationOutcome.confirmed(true),
              onRefresh: () {},
              onDeveloper: developer ?? () {},
              approvalTile: approvalTile ?? (_) => const Text('演练审批证据'),
            );
            return allocatedWidth == null
                ? workbench
                : Center(
                    child: SizedBox(width: allocatedWidth, child: workbench),
                  );
          },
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

Future<Object?> dispatchNativeWorkspaceSearch({
  String method = 'focus',
  Object? arguments,
}) async {
  final response = Completer<ByteData?>();
  const codec = StandardMethodCodec();
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        'axis/workspace-search',
        codec.encodeMethodCall(MethodCall(method, arguments)),
        response.complete,
      );
  final result = await response.future;
  return result == null ? null : codec.decodeEnvelope(result);
}

void main() {
  testWidgets(
    'native workspace search focuses narrow offline workspace without a focused editor',
    (tester) async {
      await fixture(
        tester,
        const Size(600, 600),
        integratedMacChrome: true,
        fresh: false,
      );
      await tester.tap(
        find.byKey(const ValueKey('axis-native-compact-approvals')),
      );
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('workspace-search'));
      expect(search, findsNothing);
      expect(await dispatchNativeWorkspaceSearch(method: 'unknown'), isFalse);
      expect(
        await dispatchNativeWorkspaceSearch(arguments: {'unexpected': true}),
        isFalse,
      );
      expect(search, findsNothing);
      expect(await dispatchNativeWorkspaceSearch(), isTrue);
      await tester.pumpAndSettle();
      expect(search, findsOneWidget);
      expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pumpAndSettle();
      expect(await dispatchNativeWorkspaceSearch(), isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'native workspace search preserves composing draft and current modal route',
    (tester) async {
      await fixture(tester, const Size(600, 600), integratedMacChrome: true);
      final field = find.byKey(const ValueKey('composer'));
      final composer = tester.widget<TextField>(field);
      await tester.tap(field);
      await tester.pumpAndSettle();
      const composing = TextEditingValue(
        text: '中文',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      );
      tester.testTextInput.updateEditingValue(composing);
      await tester.pump();
      expect(await dispatchNativeWorkspaceSearch(), isFalse);
      await tester.pumpAndSettle();
      expect(composer.focusNode!.hasFocus, isTrue);
      expect(composer.controller!.value, composing);
      tester.testTextInput.updateEditingValue(
        composing.copyWith(composing: TextRange.empty),
      );
      await tester.pumpAndSettle();
      final context = tester.element(field);
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => const AlertDialog(title: Text('独立测试弹窗')),
        ),
      );
      await tester.pumpAndSettle();
      expect(await dispatchNativeWorkspaceSearch(), isFalse);
      await tester.pumpAndSettle();
      expect(find.text('独立测试弹窗'), findsOneWidget);
      expect(find.byKey(const ValueKey('workspace-search')), findsNothing);
      Navigator.of(tester.element(find.text('独立测试弹窗'))).pop();
      await tester.pumpAndSettle();
      expect(await dispatchNativeWorkspaceSearch(), isTrue);
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('workspace-search'));
      final searchField = tester.widget<TextField>(search);
      expect(searchField.focusNode!.hasFocus, isTrue);
      tester.testTextInput.updateEditingValue(composing);
      await tester.pump();
      expect(await dispatchNativeWorkspaceSearch(), isFalse);
      await tester.pumpAndSettle();
      expect(searchField.focusNode!.hasFocus, isTrue);
      expect(searchField.controller!.value, composing);
      tester.testTextInput.updateEditingValue(
        composing.copyWith(composing: TextRange.empty),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('axis-native-compact-chat')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, '中文');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow native Mac navigation is compact and truthful when offline',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await fixture(
        tester,
        const Size(600, 600),
        integratedMacChrome: true,
        fresh: false,
      );
      final bar = find.byKey(const ValueKey('axis-native-compact-navigation'));
      final approval = find.byKey(
        const ValueKey('axis-native-compact-approvals'),
      );
      final chat = find.byKey(const ValueKey('axis-native-compact-chat'));
      final projects = find.byKey(
        const ValueKey('axis-native-compact-projects'),
      );
      expect(
        find.text('审批'),
        findsNothing,
        reason: 'Mac navigation hides permanent action text',
      );
      expect(bar, findsOneWidget);
      expect(tester.getSize(bar).height, lessThanOrEqualTo(40));
      expect(
        find.descendant(of: bar, matching: find.byType(Text)),
        findsNothing,
      );
      expect(
        find.descendant(
          of: approval,
          matching: find.byIcon(Icons.help_outline),
        ),
        findsOneWidget,
      );
      final data = tester.getSemantics(approval).getSemanticsData();
      expect([data.label, data.tooltip].join(" "), contains('审批状态待核实'));
      expect([data.label, data.tooltip].join(" "), contains('上次已知 1 条'));
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      await tester.tap(approval);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsNothing);
      await tester.tap(projects);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('workspace-search')), findsOneWidget);
      await tester.tap(chat);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsOneWidget);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(2, 2));
      await mouse.moveTo(tester.getCenter(approval));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text('审批状态待核实 · 上次已知 1 条'), findsOneWidget);
      await mouse.removePointer();
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  testWidgets(
    'narrow Mac pending indicator stays truthful, keyboard reachable and adapts to desktop width',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final approval = find.byKey(
        const ValueKey('axis-native-compact-approvals'),
      );
      final dot = find.byKey(const ValueKey('axis-native-compact-pending-dot'));
      final bar = find.byKey(const ValueKey('axis-native-compact-navigation'));
      await fixture(
        tester,
        const Size(390, 500),
        integratedMacChrome: true,
        english: true,
        actions: [
          for (var i = 0; i < 105; i++) {'id': 'qa-$i', 'status': 'pending'},
        ],
      );
      expect(dot, findsOneWidget);
      expect(
        find.descendant(of: bar, matching: find.byType(Text)),
        findsNothing,
      );
      expect(
        tester.widget<IconButton>(approval).tooltip,
        'Approvals · 105 pending',
      );
      expect(tester.getSize(approval), const Size(40, 32));
      expect(tester.takeException(), isNull);

      bool approvalOwnsFocus() {
        final context = FocusManager.instance.primaryFocus?.context;
        if (context == null) return false;
        if (context.widget.key ==
            const ValueKey('axis-native-compact-approvals')) {
          return true;
        }
        var found = false;
        context.visitAncestorElements((element) {
          if (element.widget.key ==
              const ValueKey('axis-native-compact-approvals')) {
            found = true;
            return false;
          }
          return true;
        });
        return found;
      }

      for (var i = 0; i < 45 && !approvalOwnsFocus(); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      expect(approvalOwnsFocus(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('composer')), findsNothing);

      tester.view.physicalSize = const Size(760, 600);
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      expect(
        find.byKey(const ValueKey('axis-workspace-approval-toggle')),
        findsOneWidget,
      );
      tester.view.physicalSize = const Size(390, 500);
      await tester.pumpAndSettle();
      expect(bar, findsOneWidget);
      expect(
        tester
            .getSemantics(approval)
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isTrue,
      );
      expect(tester.takeException(), isNull);
      final projects = find.byKey(
        const ValueKey('axis-native-compact-projects'),
      );
      expect(
        tester.widget<IconButton>(projects).tooltip,
        'Projects & chats · Search (⌘F)',
      );
      await shortcut(tester, LogicalKeyboardKey.keyF);
      final search = find.byKey(const ValueKey('workspace-search'));
      expect(search, findsOneWidget);
      expect(tester.widget<TextField>(search).focusNode!.hasFocus, isTrue);
      expect(
        tester
            .widget<Semantics>(
              find
                  .ancestor(of: projects, matching: find.byType(Semantics))
                  .first,
            )
            .properties
            .selected,
        isTrue,
      );

      await fixture(
        tester,
        const Size(390, 500),
        integratedMacChrome: true,
        english: true,
        actions: [],
      );
      expect(dot, findsNothing);
      expect(
        tester.widget<IconButton>(approval).tooltip,
        'Approvals · 0 pending',
      );
      semantics.dispose();
    },
  );

  testWidgets(
    'Mac integrated toolbar reserves traffic lights and remains one row',
    (tester) async {
      final menu = find.byKey(const ValueKey('axis-workspace-more-menu'));
      final layout = find.byKey(const ValueKey('axis-workspace-layout-menu'));
      final spacer = find.byKey(
        const ValueKey('axis-native-traffic-light-spacer'),
      );
      final toolbar = find.byKey(const ValueKey('axis-workspace-toolbar'));
      await fixture(
        tester,
        const Size(1250, 850),
        integratedMacChrome: true,
        fresh: false,
        recoverHost: () {},
        preferences: () {},
      );
      expect(tester.getSize(spacer).width, 78);
      expect(tester.getSize(toolbar).height, lessThanOrEqualTo(44));
      expect(
        tester.getRect(find.byTooltip('刷新主机')).left,
        greaterThan(tester.getRect(spacer).right),
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('axis-workspace-approval-toggle')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      expect(find.text('审批 (1)'), findsNothing);
      expect(find.text('状态未知'), findsOneWidget);
      final bottomGear = find.byKey(
        const ValueKey('axis-workspace-bottom-settings'),
      );
      expect(bottomGear.hitTestable(), findsOneWidget);
      expect(
        find.byKey(const ValueKey('axis-workspace-mobile-settings')),
        findsNothing,
      );
      expect(
        tester.getRect(bottomGear).top,
        greaterThan(tester.getRect(toolbar).bottom),
      );
      expect(find.text('本机记录（状态待核实）'), findsOneWidget);
      expect(find.text('本地演练 · 未调用 AI'), findsNothing);
      for (final width in [720.0, 390.0]) {
        tester.view.physicalSize = Size(width, 500);
        await tester.pumpAndSettle();
        expect(spacer, findsOneWidget);
        expect(menu, findsNothing);
        expect(layout, findsNothing);
        expect(find.byTooltip('恢复本地主机').hitTestable(), findsOneWidget);
        expect(find.byTooltip('刷新主机').hitTestable(), findsOneWidget);
        expect(find.byTooltip('设置 (⌘,)').hitTestable(), findsOneWidget);
        expect(bottomGear.hitTestable(), findsOneWidget);
        expect(tester.getSize(toolbar).height, lessThanOrEqualTo(44));
        expect(tester.takeException(), isNull);
      }
      expect(find.text('审批'), findsNothing);
      expect(
        find.byKey(const ValueKey('axis-native-compact-approvals')),
        findsOneWidget,
      );
      expect(find.text('本机记录'), findsOneWidget);
      expect(layout, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'bottom left settings remains one real action with panels hidden and phone retains touch access',
    (tester) async {
      var opens = 0;
      await fixture(
        tester,
        const Size(1250, 800),
        integratedMacChrome: true,
        preferences: () => opens++,
      );
      final gear = find.byKey(const ValueKey('axis-workspace-bottom-settings'));
      final topGear = find.byKey(
        const ValueKey('axis-workspace-mobile-settings'),
      );
      final route = find.byKey(const ValueKey('axis-conversation-route-label'));
      expect(gear.hitTestable(), findsOneWidget);
      expect(topGear, findsNothing);
      expect(route, findsOneWidget);
      expect(find.text('本地演练 · 未调用 AI'), findsNothing);
      final original = tester.getRect(gear);
      await tester.tap(find.byTooltip('隐藏项目与会话 (⌥⌘1)'));
      await tester.pumpAndSettle();
      expect(tester.getRect(gear), original);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('axis-projects-pane')), findsNothing);
      expect(find.byKey(const ValueKey('axis-approvals-pane')), findsNothing);
      expect(tester.getRect(gear), original);
      expect(route, findsOneWidget);
      await tester.tap(gear);
      await tester.pumpAndSettle();
      expect(opens, 1);
      tester.view.physicalSize = const Size(390, 460);
      await tester.pumpAndSettle();
      expect(gear.hitTestable(), findsOneWidget);
      expect(route, findsNothing);
      expect(find.text('本机记录'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await fixture(tester, const Size(390, 844), preferences: () => opens++);
      expect(gear, findsNothing);
      expect(topGear.hitTestable(), findsOneWidget);
      expect(tester.getSize(topGear).height, greaterThanOrEqualTo(44));
      expect(find.text('本机记录'), findsOneWidget);
      await tester.tap(topGear);
      await tester.pumpAndSettle();
      expect(opens, 2);
      expect(tester.takeException(), isNull);
    },
  );
  for (final english in [false, true]) {
    testWidgets(
      'desktop settings is one named icon with hover and keyboard access $english',
      (tester) async {
        final semantics = tester.ensureSemantics();
        var opens = 0;
        await fixture(
          tester,
          const Size(1250, 800),
          integratedMacChrome: true,
          english: english,
          preferences: () => opens++,
        );
        const key = ValueKey('axis-workspace-bottom-settings');
        final gear = find.byKey(key);
        final label = english ? 'Settings (⌘,)' : '设置 (⌘,)';
        final button = tester.widget<IconButton>(gear);
        expect(button.tooltip, label);
        expect(button.onPressed, isNotNull);
        expect(tester.getSize(gear), const Size.square(32));
        expect(
          find.descendant(of: gear, matching: find.byType(Text)),
          findsNothing,
        );
        final data = tester.getSemantics(gear).getSemanticsData();
        expect([data.label, data.tooltip], contains(label));
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        expect(opens, 0);

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(2, 2));
        await mouse.moveTo(tester.getCenter(gear));
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.text(label), findsOneWidget);
        expect(opens, 0);
        await mouse.moveTo(const Offset(2, 2));
        await tester.pumpAndSettle();

        bool gearOwnsFocus() {
          final context = FocusManager.instance.primaryFocus?.context;
          if (context == null) return false;
          if (context.widget.key == key) return true;
          var found = false;
          context.visitAncestorElements((element) {
            if (element.widget.key == key) {
              found = true;
              return false;
            }
            return true;
          });
          return found;
        }

        for (var i = 0; i < 45 && !gearOwnsFocus(); i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(gearOwnsFocus(), isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(opens, 1);
        expect(tester.takeException(), isNull);
        await mouse.removePointer();
        semantics.dispose();
      },
    );
  }

  testWidgets(
    'ordinary phone has no native chrome inset or desktop layout menu',
    (tester) async {
      await fixture(tester, const Size(390, 844));
      expect(
        find.byKey(const ValueKey('axis-native-traffic-light-spacer')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('axis-workspace-layout-menu')),
        findsNothing,
      );
      expect(find.text('审批'), findsOneWidget);
      expect(find.text('本机记录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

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
          return const MutationOutcome.confirmed(true);
        },
      );
      final copy = find.byTooltip('复制消息');
      expect(
        tester.getCenter(copy).dy,
        lessThan(tester.getCenter(find.text('演练消息内容')).dy),
      );
      await tester.tap(copy);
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
    'Chinese IME composition owns Cmd+Enter and Cmd+F until committed',
    (tester) async {
      final sent = <String>[];
      await fixture(
        tester,
        const Size(1250, 850),
        send: (sid, text, key) async {
          sent.add(text);
          return const MutationOutcome.confirmed(true);
        },
      );
      final field = find.byKey(const ValueKey('composer'));
      final composer = tester.widget<TextField>(field);
      await tester.tap(field);
      await tester.pumpAndSettle();
      const composed = TextEditingValue(
        text: '中文',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      );
      tester.testTextInput.updateEditingValue(composed);
      await tester.pump();
      expect(composer.controller!.value.composing, composed.composing);
      await shortcut(tester, LogicalKeyboardKey.enter);
      expect(sent, isEmpty);
      expect(composer.focusNode!.hasFocus, isTrue);
      expect(composer.controller!.value.composing, composed.composing);
      await shortcut(tester, LogicalKeyboardKey.keyF);
      expect(composer.focusNode!.hasFocus, isTrue);
      expect(composer.controller!.value.text, '中文');
      tester.testTextInput.updateEditingValue(
        composed.copyWith(composing: TextRange.empty),
      );
      await tester.pump();
      await shortcut(tester, LogicalKeyboardKey.keyF);
      final searchField = find.byKey(const ValueKey('workspace-search'));
      final search = tester.widget<TextField>(searchField);
      expect(search.focusNode!.hasFocus, isTrue);
      await shortcut(tester, LogicalKeyboardKey.enter);
      expect(sent, isEmpty);
      tester.testTextInput.updateEditingValue(composed);
      await tester.pump();
      await shortcut(tester, LogicalKeyboardKey.keyF);
      expect(search.focusNode!.hasFocus, isTrue);
      expect(search.controller!.value.composing, composed.composing);
      // Commit the search's IME input then clear it without sending anything.
      tester.testTextInput.updateEditingValue(const TextEditingValue());
      await tester.pumpAndSettle();
      await tester.tap(field);
      await tester.pumpAndSettle();
      await shortcut(tester, LogicalKeyboardKey.enter);
      expect(sent, ['中文']);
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
  testWidgets(
    'connection settings exposes developer tools without a permanent tech label',
    (tester) async {
      var opened = 0;
      await fixture(tester, const Size(390, 844), developer: () => opened++);
      expect(find.text('本机记录'), findsOneWidget);
      expect(find.text('连接与开发者工具'), findsNothing);
      expect(
        find.byKey(const ValueKey('axis-workspace-more-menu')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('axis-workspace-mobile-settings')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-connection')),
      );
      await tester.pumpAndSettle();
      expect(find.text('连接与开发者工具'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('axis-settings-developer')));
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(find.text('连接与开发者工具'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'known first rejection unlocks the original draft for editing and a new attempt',
    (tester) async {
      final submitted = <({String session, String text, String key})>[];
      await fixture(
        tester,
        const Size(1250, 850),
        send: (sid, text, key) async {
          submitted.add((session: sid, text: text, key: key));
          return submitted.length == 1
              ? const MutationOutcome.rejected()
              : const MutationOutcome.confirmed(true);
        },
      );
      final field = find.byKey(const ValueKey('composer'));
      final button = find.byKey(const ValueKey('send'));
      await tester.enterText(field, '留存草稿');
      await tester.pump();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(submitted, hasLength(1));
      expect(tester.widget<TextField>(field).readOnly, isFalse);
      expect(tester.widget<TextField>(field).controller!.text, '留存草稿');
      expect(find.text('重试原消息'), findsNothing);
      await tester.enterText(field, '修改草稿');
      await tester.pump();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(submitted, hasLength(2));
      expect(submitted.last.text, '修改草稿');
      expect(submitted.last.key, isNot(submitted.first.key));
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      await tester.pump(const Duration(milliseconds: 300));
    },
  );

  testWidgets(
    'unknown followed by rejection retains the exact request and prevents retargeting',
    (tester) async {
      final submitted = <({String session, String text, String key})>[];
      final selected = ValueNotifier<String>('s1');
      addTearDown(selected.dispose);
      final selectionRequests = <String>[];
      await fixture(
        tester,
        const Size(1250, 850),
        selectedSession: selected,
        select: selectionRequests.add,
        send: (sid, text, key) async {
          submitted.add((session: sid, text: text, key: key));
          return switch (submitted.length) {
            1 => const MutationOutcome.unknown(),
            2 => const MutationOutcome.rejected(),
            _ => const MutationOutcome.confirmed(true),
          };
        },
      );
      final field = find.byKey(const ValueKey('composer'));
      final button = find.byKey(const ValueKey('send'));
      await tester.enterText(field, '不重放新请求');
      await tester.pump();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('重试原消息'), findsOneWidget);
      expect(tester.widget<TextField>(field).readOnly, isTrue);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(submitted, hasLength(2));
      expect(submitted[1], submitted[0]);
      expect(find.text('重试原消息'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, '不重放新请求');
      await tester.tap(
        find.byKey(const ValueKey('axis-workspace-bottom-settings')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-connection')),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ListTile>(
              find.byKey(const ValueKey('axis-settings-developer')),
            )
            .enabled,
        isFalse,
      );
      expect(find.text('请先核实连接或处理原请求，再进入对应工具。'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      selected.value = 's2';
      await tester.pumpAndSettle();
      expect(find.text('回到原会话'), findsOneWidget);
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
      await tester.tap(find.text('回到原会话'));
      await tester.pumpAndSettle();
      expect(selectionRequests, ['s1']);
      selected.value = 's1';
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(submitted, hasLength(3));
      expect(submitted[2], submitted[0]);
      expect(find.text('重试原消息'), findsNothing);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      await tester.pump(const Duration(milliseconds: 300));
    },
  );

  testWidgets(
    'definitive creation rejection preserves name draft, and approval uncertainty survives rejection',
    (tester) async {
      final creations = <({String name, String key})>[];
      final approvals = <({String session, String key})>[];
      await fixture(
        tester,
        const Size(1250, 850),
        createProject: (name, key) async {
          creations.add((name: name, key: key));
          return const MutationOutcome.rejected();
        },
        approve: (session, key) async {
          approvals.add((session: session, key: key));
          return switch (approvals.length) {
            1 => const MutationOutcome.unknown(),
            2 => const MutationOutcome.rejected(),
            _ => const MutationOutcome.confirmed(true),
          };
        },
      );
      await tester.tap(find.byKey(const ValueKey('create-demo-project')));
      await tester.pumpAndSettle();
      final name = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      );
      await tester.enterText(name, '原项目名');
      await tester.tap(find.widgetWithText(FilledButton, '创建'));
      await tester.pumpAndSettle();
      expect(find.text('重试创建项目'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('create-demo-project')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(name).controller!.text, '原项目名');
      await tester.enterText(name, '修改项目名');
      await tester.tap(find.widgetWithText(FilledButton, '创建'));
      await tester.pumpAndSettle();
      expect(creations, hasLength(2));
      expect(creations[0].key, isNot(creations[1].key));
      expect(creations[1].name, '修改项目名');
      await tester.tap(find.text('创建审批'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重试原审批请求'));
      await tester.pumpAndSettle();
      expect(approvals[1], approvals[0]);
      expect(find.text('重试原审批请求'), findsOneWidget);
      await tester.tap(find.text('重试原审批请求'));
      await tester.pumpAndSettle();
      expect(approvals, hasLength(3));
      expect(approvals[2], approvals[0]);
      expect(find.text('创建审批'), findsOneWidget);
    },
  );
  testWidgets(
    'compact sidebar creates inline, shows full clipped names and clears real search',
    (tester) async {
      final longProject =
          'A deliberately long project title for the actual narrow sidebar';
      final longSession =
          'A long conversation title that should never collide with the neighboring panel';
      await fixture(
        tester,
        const Size(1050, 690),
        english: true,
        firstProjectName: longProject,
        firstSessionTitle: longSession,
      );
      final project = find.byKey(const ValueKey('create-demo-project'));
      final session = find.byKey(const ValueKey('create-demo-session'));
      expect(project, findsOneWidget);
      expect(session, findsOneWidget);
      expect(find.byTooltip('New project'), findsOneWidget);
      expect(find.byTooltip('New conversation'), findsOneWidget);
      expect(
        tester.getCenter(project).dy,
        closeTo(tester.getCenter(find.text('Projects')).dy, 2),
      );
      expect(
        tester.getCenter(session).dy,
        closeTo(tester.getCenter(find.text('Conversations')).dy, 2),
      );
      expect(find.text('Layout'), findsNothing);
      expect(
        find.byWidgetPredicate((w) => w is Tooltip && w.message == longProject),
        findsWidgets,
      );
      expect(
        find.byWidgetPredicate((w) => w is Tooltip && w.message == longSession),
        findsWidgets,
      );
      final search = find.byKey(const ValueKey('workspace-search'));
      await tester.enterText(search, 'not-in-this-list');
      await tester.pumpAndSettle();
      expect(find.text('No matching projects or chats'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('clear-workspace-search')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      expect(find.text(longProject), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'inspector filters authoritative actions without changing requests and shows results again',
    (tester) async {
      final pending = {
        'id': 'pending-one',
        'status': 'pending',
        'realLabel': '真实待处理审批',
      };
      final approved = {
        'id': 'approved-one',
        'status': 'succeeded',
        'realLabel': '真实批准结果',
      };
      final rejected = {
        'id': 'rejected-one',
        'status': 'rejected',
        'realLabel': '真实拒绝结果',
      };
      int called = 0;
      await fixture(
        tester,
        const Size(1250, 850),
        actions: [pending, approved, rejected],
        approvalTile: (a) => Text(
          a['realLabel'] as String,
          key: ValueKey<String>(a['id'] as String),
        ),
        approve: (_, _) async {
          called++;
          return const MutationOutcome.confirmed(true);
        },
      );
      expect(find.byKey(const ValueKey('pending-one')), findsOneWidget);
      expect(find.byKey(const ValueKey('approved-one')), findsOneWidget);
      expect(find.byKey(const ValueKey('rejected-one')), findsOneWidget);
      expect(find.text('3 条记录'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('inspector-pending')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pending-one')), findsOneWidget);
      expect(find.byKey(const ValueKey('approved-one')), findsNothing);
      expect(find.byKey(const ValueKey('rejected-one')), findsNothing);
      expect(find.text('审批 (1)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('inspector-all')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('approved-one')), findsOneWidget);
      expect(find.byKey(const ValueKey('rejected-one')), findsOneWidget);
      expect(called, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pending filter and count include unresolved local terminal decision exactly once',
    (tester) async {
      await fixture(
        tester,
        const Size(1250, 850),
        actions: [
          {'id': 'pending', 'status': 'pending'},
          {'id': 'uncertain', 'status': 'succeeded'},
          {'id': 'other', 'status': 'rejected'},
        ],
        unconfirmedDecisionIds: {'pending', 'uncertain', 'not-current'},
        approvalTile: (a) => Text(a['id'] as String),
      );
      expect(find.text('审批 (2)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('inspector-pending')));
      await tester.pumpAndSettle();
      expect(find.text('待处理 (2)'), findsOneWidget);
      expect(find.text('pending'), findsOneWidget);
      expect(find.text('uncertain'), findsOneWidget);
      expect(find.text('other'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'compact keyboard preserves retry original approval key and binding',
    (tester) async {
      final requests = <(String, String)>[];
      await fixture(
        tester,
        const Size(390, 844),
        approve: (sid, key) async {
          requests.add((sid, key));
          return requests.length == 1
              ? const MutationOutcome.unknown()
              : const MutationOutcome.confirmed(true);
        },
      );
      await tester.tap(find.text('创建审批'));
      await tester.pumpAndSettle();
      expect(requests, hasLength(1));
      tester.view.viewInsets = const FakeViewPadding(bottom: 420);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      final retry = find.text('重试原审批请求');
      expect(retry.hitTestable(), findsOneWidget);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(requests, hasLength(2));
      expect(requests.last, requests.first);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mobile pending inspector empty state distinguishes recorded terminal results',
    (tester) async {
      await fixture(
        tester,
        const Size(390, 844),
        actions: [
          {'id': 'finished', 'status': 'succeeded'},
        ],
        approvalTile: (_) => const Text('真实已完成演练'),
      );
      await tester.tap(find.text('审批'));
      await tester.pumpAndSettle();
      expect(find.text('真实已完成演练'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('inspector-pending')));
      await tester.pumpAndSettle();
      expect(find.text('暂无待处理审批'), findsOneWidget);
      expect(find.text('真实已完成演练'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('inspector-all')));
      await tester.pumpAndSettle();
      expect(find.text('真实已完成演练'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Mac phone management is a real settings item, remote mobile hides developer tools',
    (tester) async {
      var visits = 0;
      await fixture(
        tester,
        const Size(1250, 820),
        remoteDevices: () => visits++,
      );
      expect(
        find.byKey(const ValueKey('axis-workspace-more-menu')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('axis-workspace-bottom-settings')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-connection')),
      );
      await tester.pumpAndSettle();
      final item = find.byKey(const ValueKey('axis-settings-phone-devices'));
      expect(item, findsOneWidget);
      expect(find.text('手机与设备'), findsOneWidget);
      await tester.tap(item);
      await tester.pumpAndSettle();
      expect(visits, 1);
      await fixture(
        tester,
        const Size(390, 844),
        showDeveloperTools: false,
        admin: false,
        english: true,
      );
      expect(
        find.byKey(const ValueKey('axis-workspace-more-menu')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('axis-workspace-remote-devices-item')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey('axis-workspace-mobile-settings')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('axis-settings-section-connection')),
        findsNothing,
      );
    },
  );
}
