// Synthetic only: many projects and conversations must not hide daily actions.
import 'dart:io';

import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/mutation_recovery.dart';
import 'package:axis_client/workbench.dart';
import 'package:axis_client/workspace_layout.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'workbench_chrome_visual_test.dart' show capture, qaDir;
import 'workbench_adaptive_layout_test.dart' show focusByTab;

class _Store implements WorkspaceLayoutStore {
  @override
  Future<WorkspaceLayout?> load() async => WorkspaceLayout();
  @override
  Future<void> save(WorkspaceLayout layout) async {}
}

const _projectList = PageStorageKey('axis-project-list-scroll');
const _sessionList = PageStorageKey('axis-session-list-scroll');
const _combinedList = PageStorageKey('axis-nav-combined-scroll');
const _newSession = ValueKey('create-demo-session');
const _search = ValueKey('workspace-search');

Finder _scrollable(Key key) =>
    find.descendant(of: find.byKey(key), matching: find.byType(Scrollable));

Future<void> _keyChord(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pumpAndSettle();
}

void main() {
  for (final (size, english, dark) in [
    (const Size(1250, 850), false, true),
    (const Size(1050, 760), true, false),
    (const Size(760, 690), false, false),
  ]) {
    testWidgets('scalable sidebar ${size.width} both groups remain reachable', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final semantics = tester.ensureSemantics();
      String tr(String zh, String en) => english ? en : zh;
      final root = GlobalKey(),
          selected = ValueNotifier('s1'),
          large = ValueNotifier(true);
      final store = _Store();
      var theme = AxisTheme.create(dark ? Brightness.dark : Brightness.light);
      if (qaDir.isNotEmpty) {
        await tester.runAsync(() async {
          final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
          if (await font.exists()) {
            await (FontLoader(
              'AxisNavigationQA',
            )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
            theme = theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: 'AxisNavigationQA'),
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
      final creates = <(String, String)>[], switches = <String>[];
      int sends = 0;
      final projects = [
        for (var i = 1; i <= 26; i++)
          {
            'id': 'p$i',
            'name': i == 1
                ? tr('产品设计工作室', 'Product design studio')
                : tr('创作项目 $i', 'Creative project $i'),
          },
      ];
      final sessions = [
        for (var i = 1; i <= 26; i++)
          {
            'id': 's$i',
            'projectId': 'p1',
            'title': tr('会话 $i：工作计划', 'Chat $i: work plan'),
            'messageCount': 0,
            'pendingCount': i == 3 ? 1 : 0,
          },
        {
          'id': 'cross',
          'projectId': 'p26',
          'title': 'Cross target',
          'messageCount': 0,
          'pendingCount': 0,
        },
      ];
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme,
            home: Scaffold(
              body: ListenableBuilder(
                listenable: Listenable.merge([selected, large]),
                builder: (context, _) => AxisWorkbench(
                  data: {
                    'projects': large.value
                        ? projects
                        : projects.take(2).toList(),
                    'sessions': large.value
                        ? sessions
                        : sessions.take(2).toList(),
                    'selectedSessionId': selected.value,
                    'messages': [],
                    'actions': [],
                  },
                  english: english,
                  fresh: true,
                  busy: false,
                  admin: true,
                  integratedMacChrome: true,
                  deviceName: 'Synthetic',
                  host: 'Local fixture',
                  sequence: 1,
                  notice: '',
                  layoutStore: store,
                  onSelect: (value) {
                    switches.add(value);
                    selected.value = value;
                  },
                  onCreateProject: (_, _) async =>
                      const MutationOutcome.unknown(),
                  onCreateSession: (project, title, _) async {
                    creates.add((project, title));
                    return const MutationOutcome.unknown();
                  },
                  onSend: (_, _, _) async {
                    sends++;
                    return const MutationOutcome.unknown();
                  },
                  onRequestApproval: (_, _) async =>
                      const MutationOutcome.unknown(),
                  onRefresh: () {},
                  onDeveloper: () {},
                  onPreferences: () {},
                  approvalTile: (_) => const SizedBox(),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final projectHeading = find.text(tr('项目', 'Projects'));
      final chatHeading = find.text(tr('会话', 'Conversations'));
      final creation = find.byKey(_newSession);
      final projectLast = find.byKey(const ValueKey('workspace-project-p26'));
      final sessionLast = find.byKey(const ValueKey('workspace-session-s26'));
      expect(projectHeading.hitTestable(), findsOneWidget);
      expect(chatHeading.hitTestable(), findsOneWidget);
      expect(creation.hitTestable(), findsOneWidget);
      expect(
        find.byKey(const ValueKey('workspace-session-s1')).hitTestable(),
        findsOneWidget,
      );
      expect(find.byTooltip(tr('新建会话', 'New conversation')), findsOneWidget);
      final pScroll = _scrollable(_projectList),
          sScroll = _scrollable(_sessionList);
      expect(pScroll, findsOneWidget);
      expect(sScroll, findsOneWidget);
      expect(find.bySemanticsLabel(tr('项目列表', 'Project list')), findsOneWidget);
      expect(
        find.bySemanticsLabel(tr('会话列表', 'Conversation list')),
        findsOneWidget,
      );
      ScrollPosition pos(Finder finder) =>
          tester.state<ScrollableState>(finder).position;
      expect(pos(pScroll).maxScrollExtent, greaterThan(0));
      expect(pos(sScroll).maxScrollExtent, greaterThan(0));
      final creationCenter = tester.getCenter(creation);
      final name =
          '${size.width.toInt()}-${dark ? 'dark' : 'light'}-${english ? 'en' : 'zh'}';
      await capture(tester, root, 'many-$name');
      await tester.scrollUntilVisible(projectLast, 160, scrollable: pScroll);
      await tester.pumpAndSettle();
      expect(projectLast.hitTestable(), findsOneWidget);
      expect(pos(sScroll).pixels, 0);
      expect(tester.getCenter(creation), creationCenter);
      await tester.scrollUntilVisible(sessionLast, 160, scrollable: sScroll);
      await tester.pumpAndSettle();
      expect(sessionLast.hitTestable(), findsOneWidget);
      expect(projectLast.hitTestable(), findsOneWidget);
      expect(tester.getCenter(creation), creationCenter);
      await capture(tester, root, 'ends-$name');
      // Even after scrolling both lists, Tab can reach and open the fixed
      // new-conversation action. Cancel does not mutate either list.
      await focusByTab(tester, _newSession);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, tr('取消', 'Cancel')));
      await tester.pumpAndSettle();
      expect(creates, isEmpty);

      // Search shortcut and explicit cross-project result still select the
      // correct conversation, without creating in an ambiguous global result.
      final composer = find.byKey(const ValueKey('composer'));
      await tester.enterText(composer, 'private synthetic draft');
      await _keyChord(tester, LogicalKeyboardKey.keyF);
      final search = find.byKey(_search);
      expect(tester.widget<TextField>(search).focusNode!.hasFocus, true);
      await tester.enterText(search, 'Cross target');
      await tester.pumpAndSettle();
      expect(creation, findsNothing);
      final cross = find.byKey(const ValueKey('workspace-session-cross'));
      expect(cross.hitTestable(), findsOneWidget);
      expect(
        find.text(tr('项目 · 创作项目 26', 'In Creative project 26')),
        findsOneWidget,
      );
      await capture(tester, root, 'search-$name');
      await tester.tap(cross);
      await tester.pumpAndSettle();
      expect(switches.last, 'cross');
      await tester.tap(search);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(search).controller!.text, isEmpty);
      // Shift back using the authorized search result, keeping original draft.
      await tester.enterText(search, tr('会话 1：工作计划', 'Chat 1: work plan'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('workspace-session-s1')));
      await tester.pumpAndSettle();
      expect(switches.last, 's1');
      expect(
        tester.widget<TextField>(composer).controller!.text,
        'private synthetic draft',
      );
      await tester.tap(search);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(creation.hitTestable(), findsOneWidget);

      // Short desktop and narrow navigation have a reliable continuous list;
      // returning to desktop restores the separate bounded regions.
      tester.view.physicalSize = Size(size.width, 300);
      await tester.pumpAndSettle();
      expect(find.byKey(_combinedList), findsOneWidget);
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(creation.hitTestable(), findsOneWidget);
      expect(find.byKey(_sessionList), findsOneWidget);
      // Same source, small lists: project body adapts to content.
      large.value = false;
      await tester.pumpAndSettle();
      expect(pos(_scrollable(_projectList)).maxScrollExtent, 0);
      expect(tester.getSize(find.byKey(_projectList)).height, lessThan(100));
      expect(creation.hitTestable(), findsOneWidget);
      await capture(tester, root, 'few-$name');

      // Real UI creation in the current, bound project; pending state remains
      // explicit rather than allowing retargeting.
      await tester.tap(creation);
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      await tester.enterText(
        find.descendant(of: dialog, matching: find.byType(TextField)),
        'Synthetic new chat',
      );
      await tester.tap(find.widgetWithText(FilledButton, tr('创建', 'Create')));
      await tester.pumpAndSettle();
      expect(creates, [('p1', 'Synthetic new chat')]);
      expect(
        find.text(tr('重试创建会话', 'Retry conversation')).hitTestable(),
        findsOneWidget,
      );
      expect(sends, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      selected.dispose();
      large.dispose();
      semantics.dispose();
    });
  }
}
