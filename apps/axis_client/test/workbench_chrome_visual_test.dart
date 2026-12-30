// Native-workbench chrome and content-axis QA from synthetic data only.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/mutation_recovery.dart';
import 'package:axis_client/workbench.dart';
import 'package:axis_client/workspace_layout.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const qaDir = String.fromEnvironment('AXIS_CHROME_QA_DIR');

class _LayoutStore implements WorkspaceLayoutStore {
  @override
  Future<WorkspaceLayout?> load() async => WorkspaceLayout();
  @override
  Future<void> save(WorkspaceLayout layout) async {}
}

Future<void> capture(WidgetTester tester, GlobalKey key, String name) async {
  if (qaDir.isEmpty) return;
  await tester.runAsync(() async {
    final image =
        await (key.currentContext!.findRenderObject() as RenderRepaintBoundary)
            .toImage();
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(qaDir).create(recursive: true);
    await File('$qaDir/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  for (final entry in [
    (Size(1250, 850), false, Brightness.dark),
    (Size(1050, 760), true, Brightness.light),
    (Size(760, 690), false, Brightness.light),
    (Size(600, 600), true, Brightness.dark),
    (Size(390, 844), false, Brightness.light),
  ]) {
    testWidgets('chrome visual ${entry.$1.width} ${entry.$3.name} english=${entry.$2}', (
      tester,
    ) async {
      final size = entry.$1, english = entry.$2, dark = entry.$3;
      final phone = size.width == 390;
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      String tr(String zh, String en) => english ? en : zh;
      var theme = AxisTheme.create(dark);
      if (qaDir.isNotEmpty) {
        await tester.runAsync(() async {
          final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
          if (await font.exists()) {
            await (FontLoader(
              'AxisChromeQA',
            )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
            theme = theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: 'AxisChromeQA'),
              tooltipTheme: theme.tooltipTheme.copyWith(
                textStyle: theme.tooltipTheme.textStyle?.copyWith(
                  fontFamily: 'AxisChromeQA',
                ),
              ),
            );
          }
          final icons = File(
            'build/macos/Build/Products/Debug/Axis.app/Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
          );
          if (await icons.exists()) {
            await (FontLoader(
              'MaterialIcons',
            )..addFont(icons.readAsBytes().then(ByteData.sublistView))).load();
          }
        });
      }
      final key = GlobalKey();
      final freshness = ValueNotifier(true);
      addTearDown(freshness.dispose);
      var sends = 0, refreshes = 0, preferenceActions = 0;
      final project = tr('产品设计工作室', 'Product design studio');
      final session = tr(
        '工作台体验：整理任务与流程',
        'Workspace design: arrange tasks & flows',
      );
      final selected = tr('当前会话实例', 'Current conversation example');
      final store = _LayoutStore();
      final data = {
        'projects': [
          {'id': 'p1', 'name': project},
          {'id': 'p2', 'name': tr('知识管理', 'Knowledge base')},
        ],
        'sessions': [
          {
            'id': 's1',
            'projectId': 'p1',
            'title': session,
            'messageCount': 3,
            'pendingCount': 0,
          },
          {
            'id': 's2',
            'projectId': 'p1',
            'title': selected,
            'messageCount': 0,
            'pendingCount': 0,
          },
        ],
        'selectedSessionId': 's1',
        'messages': [
          {
            'seq': 1,
            'id': 'm1',
            'sessionId': 's1',
            'role': 'assistant',
            'body': tr(
              '我们先把项目目标和主要操作梳理清楚。\n工作台需要帮助你找到当前会话、阅读进展，并在需要时查看审批。',
              'First, clarify the goal and the primary action.\nThe workspace should help you locate a conversation, follow progress, and review approvals when needed.',
            ),
            'createdAt': 1700000000000,
            'actionId': null,
          },
          {
            'seq': 2,
            'id': 'm2',
            'sessionId': 's1',
            'role': 'user',
            'body': tr(
              '先把界面整理得清晰一些。',
              'Let’s make the interface easier to scan.',
            ),
            'createdAt': 1700000060000,
            'actionId': null,
          },
          {
            'seq': 3,
            'id': 'm3',
            'sessionId': 's1',
            'role': 'assistant',
            'body': tr(
              '可以。我们保留现有任务和消息，把状态与操作放到它们所属的位置。',
              'Yes. We can keep the existing tasks and messages while bringing controls closer to their context.',
            ),
            'createdAt': 1700000120000,
            'actionId': null,
          },
        ],
        'actions': [],
      };
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme,
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: freshness,
                builder: (context, currentFresh, _) => AxisWorkbench(
                  data: data,
                  english: english,
                  fresh: currentFresh,
                  busy: false,
                  admin: true,
                  integratedMacChrome: !phone,
                  deviceName: 'Synthetic',
                  host: 'Local fixture',
                  sequence: 3,
                  notice: '',
                  layoutStore: store,
                  onSelect: (_) {},
                  onCreateProject: (_, _) async =>
                      const MutationOutcome.unknown(),
                  onCreateSession: (_, _, _) async =>
                      const MutationOutcome.unknown(),
                  onSend: (_, _, _) async {
                    sends++;
                    return const MutationOutcome.unknown();
                  },
                  onRequestApproval: (_, _) async =>
                      const MutationOutcome.unknown(),
                  onRefresh: () => refreshes++,
                  onDeveloper: () {},
                  onPreferences: () => preferenceActions++,
                  approvalTile: (_) => const SizedBox(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('axis-native-traffic-light-spacer')),
        phone ? findsNothing : findsOneWidget,
      );
      expect(find.byKey(const ValueKey('composer')), findsOneWidget);
      if (!phone) {
        final header = tester.getRect(
          find.byKey(const ValueKey('axis-conversation-heading')),
        );
        final input = tester.getRect(
          find.byKey(const ValueKey('axis-composer-frame')),
        );
        expect(header.left, closeTo(input.left, 0.01));
        expect(header.right, closeTo(input.right, 0.01));
        if (size.width >= 720) {
          expect(
            tester
                .getSize(find.byKey(const ValueKey('axis-projects-divider')))
                .width,
            WorkspaceLayout.divider,
          );
        }
      }
      await capture(
        tester,
        key,
        '${size.width.toInt()}-${dark.name}-${english ? 'en' : 'zh'}',
      );
      if (size.width >= 1050) {
        final approval = find.byKey(
          const ValueKey('axis-workspace-approval-toggle'),
        );
        final before = tester
            .getRect(find.byKey(const ValueKey('axis-central-slot')))
            .width;
        await tester.tap(approval);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('axis-approvals-pane')), findsNothing);
        expect(
          tester.getRect(find.byKey(const ValueKey('axis-central-slot'))).width,
          greaterThan(before),
        );
        expect(approval.hitTestable(), findsOneWidget);
        await capture(
          tester,
          key,
          '${size.width.toInt()}-${dark.name}-${english ? 'en' : 'zh'}-chat-first-preview',
        );
        await tester.tap(approval);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('axis-approvals-pane')),
          findsOneWidget,
        );
      }
      await tester.tap(find.byTooltip(tr('刷新主机', 'Refresh host')));
      await tester.pumpAndSettle();
      expect(refreshes, 1);
      await tester.tap(
        find.byTooltip(
          phone ? tr('设置', 'Settings') : tr('设置 (⌘,)', 'Settings (⌘,)'),
        ),
      );
      await tester.pumpAndSettle();
      expect(preferenceActions, 1);
      if (size.width >= 720) {
        final input = find.byKey(const ValueKey('composer'));
        await tester.tap(input);
        await tester.enterText(input, 'draft preserved');
        await tester.pumpAndSettle();
        final frame =
            tester
                    .widget<Container>(
                      find.byKey(const ValueKey('axis-composer-frame')),
                    )
                    .decoration!
                as BoxDecoration;
        expect((frame.border! as Border).top.color, theme.colorScheme.primary);
        expect(
          tester.widget<TextField>(input).controller!.text,
          'draft preserved',
        );
      }
      expect(sends, 0);
      final send = find.byKey(const ValueKey('send'));
      if (phone) {
        expect(
          find.descendant(of: send, matching: find.text(tr('发送', 'Send'))),
          findsOneWidget,
        );
        expect(tester.getSize(send).height, greaterThanOrEqualTo(44));
      }
      if (size.width >= 1050) {
        final mouse = await tester.createGesture(
          kind: ui.PointerDeviceKind.mouse,
        );
        final gear = find.byKey(
          const ValueKey('axis-workspace-bottom-settings'),
        );
        await mouse.addPointer(location: tester.getCenter(gear));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(find.text(tr('设置 (⌘,)', 'Settings (⌘,)')), findsOneWidget);
        await capture(
          tester,
          key,
          '${size.width.toInt()}-${dark.name}-${english ? 'en' : 'zh'}-settings-hover',
        );
        await mouse.moveTo(tester.getCenter(send));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(
          find.text(
            tr(
              '发送 · 输入框内 Cmd+Enter / Shift+Enter · Enter 换行',
              'Send · Cmd+Enter / Shift+Enter in composer · Enter inserts a newline',
            ),
          ),
          findsOneWidget,
        );
        await capture(
          tester,
          key,
          '${size.width.toInt()}-${dark.name}-${english ? 'en' : 'zh'}-send-hover',
        );
        await mouse.removePointer();
        await tester.pumpAndSettle();
        expect(sends, 0);
        expect(preferenceActions, 1);
        await tester.tap(send);
        await tester.pumpAndSettle();
        expect(sends, 1);
        expect(
          find.descendant(
            of: send,
            matching: find.text(tr('重试原消息', 'Retry message')),
          ),
          findsOneWidget,
        );
        await capture(
          tester,
          key,
          '${size.width.toInt()}-${dark.name}-${english ? 'en' : 'zh'}-retained-retry',
        );
        // The same synthetic snapshot becomes stale. The UI is read-only;
        // the retained request stays visible without an automatic send.
        freshness.value = false;
        await tester.pumpAndSettle();
        expect(tester.widget<FilledButton>(send).onPressed, isNull);
        expect(
          find.text(tr('审批待核实 · 上次 0', 'Unconfirmed · last 0')),
          findsOneWidget,
        );
        await capture(
          tester,
          key,
          '${size.width.toInt()}-${dark.name}-${english ? 'en' : 'zh'}-unknown',
        );
        expect(sends, 1);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }
}
