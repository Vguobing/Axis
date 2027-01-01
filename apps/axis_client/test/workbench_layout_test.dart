import 'dart:async';

import 'package:axis_client/workspace_layout.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'workbench_ux_test.dart' show fixture;

class MemoryLayoutStore implements WorkspaceLayoutStore {
  MemoryLayoutStore({this.value, this.delayed, this.firstSaveGate});
  WorkspaceLayout? value;
  Completer<WorkspaceLayout?>? delayed;
  final saves = <WorkspaceLayout>[];
  final started = <WorkspaceLayout>[];
  Completer<void>? firstSaveGate;
  bool failSave = false;

  @override
  Future<WorkspaceLayout?> load() async =>
      delayed == null ? value : delayed!.future;
  @override
  Future<void> save(WorkspaceLayout layout) async {
    if (failSave) throw StateError('synthetic store unavailable');
    started.add(layout);
    if (started.length == 1 && firstSaveGate != null) {
      await firstSaveGate!.future;
    }
    saves.add(layout);
    value = layout;
  }
}

final projectsPane = find.byKey(const ValueKey('axis-projects-pane'));
final approvalsPane = find.byKey(const ValueKey('axis-approvals-pane'));
final chatPane = find.byKey(const ValueKey('axis-chat-pane'));
final projectsDivider = find.byKey(const ValueKey('axis-projects-divider'));
final approvalsDivider = find.byKey(const ValueKey('axis-approvals-divider'));
final composerFinder = find.byKey(const ValueKey('composer'));
final layoutMenu = find.byKey(const ValueKey('axis-workspace-layout-menu'));

List<Map<String, dynamic>> history() => [
  for (var i = 0; i < 38; i++)
    {
      'id': 'msg-$i',
      'role': 'assistant',
      'body': '消息 $i · ${'一段测试历史，保留阅读位置。' * 4}',
    },
];

Future<void> menu(WidgetTester tester, String label) async {
  await tester.tap(
    find.byKey(const ValueKey('axis-workspace-bottom-settings')),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('axis-settings-section-layout')));
  await tester.pumpAndSettle();
  final control = label == '恢复默认布局'
      ? find.byKey(const ValueKey('axis-settings-layout-reset'))
      : find.byKey(const ValueKey('axis-settings-layout-focus'));
  await tester.ensureVisible(control);
  await tester.tap(control);
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, '完成'));
  await tester.pumpAndSettle();
}

double width(WidgetTester tester, Finder finder) =>
    tester.getSize(finder).width;

void main() {
  testWidgets(
    'drag both dividers and keep the center draft/scroll state stable',
    (tester) async {
      final store = MemoryLayoutStore();
      await fixture(
        tester,
        const Size(1250, 850),
        layoutStore: store,
        messages: history(),
      );
      final startLeft = width(tester, projectsPane);
      final startRight = width(tester, approvalsPane);
      expect(startLeft, 238);
      expect(startRight, 300);
      final draft = tester.widget<TextField>(composerFinder).controller!;
      await tester.enterText(composerFinder, '未发送草稿');
      await tester.pumpAndSettle();
      final chatElement = tester.element(composerFinder);
      final scroll = tester
          .widget<ListView>(
            find.byKey(const PageStorageKey('axis-chat-scroll-s1')),
          )
          .controller!;
      scroll.jumpTo(220);
      await tester.pumpAndSettle();
      await tester.drag(projectsDivider, const Offset(96, 0));
      await tester.pumpAndSettle();
      expect(width(tester, projectsPane), greaterThan(startLeft + 45));
      expect(width(tester, approvalsPane), startRight);
      expect(width(tester, chatPane), greaterThanOrEqualTo(380));
      expect(store.saves, hasLength(1));
      final resizedLeft = width(tester, projectsPane);
      await tester.drag(approvalsDivider, const Offset(-90, 0));
      await tester.pumpAndSettle();
      expect(width(tester, approvalsPane), greaterThan(startRight + 45));
      expect(width(tester, projectsPane), resizedLeft);
      expect(width(tester, chatPane), greaterThanOrEqualTo(380));
      expect(store.saves, hasLength(2));
      expect(tester.element(composerFinder), same(chatElement));
      expect(tester.widget<TextField>(composerFinder).controller, same(draft));
      expect(draft.text, '未发送草稿');
      expect(
        tester.widget<TextField>(composerFinder).focusNode!.hasFocus,
        isTrue,
      );
      // Pixel-position retention across wrapping widths, not a claim that
      // the same semantic message anchor remains at the top after reflow.
      expect(scroll.position.pixels, closeTo(220, 1));
      await tester.drag(projectsDivider, const Offset(1100, 0));
      await tester.pumpAndSettle();
      expect(width(tester, projectsPane), lessThanOrEqualTo(420));
      expect(width(tester, chatPane), greaterThanOrEqualTo(379.99));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'focus mode restores independent collapse and reset; count never disappears',
    (tester) async {
      final store = MemoryLayoutStore();
      await fixture(tester, const Size(1250, 850), layoutStore: store);
      await tester.drag(projectsDivider, const Offset(90, 0));
      await tester.pumpAndSettle();
      final adjusted = width(tester, projectsPane);
      await tester.tap(find.text('审批 (1)'));
      await tester.pumpAndSettle();
      expect(approvalsPane, findsNothing);
      final saveCount = store.saves.length;
      await tester.enterText(composerFinder, '专注模式草稿');
      await tester.pumpAndSettle();
      final chatElement = tester.element(composerFinder);
      await menu(tester, '进入专注模式');
      expect(projectsPane, findsNothing);
      expect(approvalsPane, findsNothing);
      expect(find.text('审批 (1)'), findsOneWidget);
      expect(width(tester, chatPane), 1250);
      expect(tester.element(composerFinder), same(chatElement));
      expect(store.saves, hasLength(saveCount));
      await menu(tester, '退出专注模式');
      expect(width(tester, projectsPane), adjusted);
      expect(approvalsPane, findsNothing);
      expect(
        tester.widget<TextField>(composerFinder).controller!.text,
        '专注模式草稿',
      );
      await tester.tap(find.text('审批 (1)'));
      await tester.pumpAndSettle();
      expect(width(tester, approvalsPane), 300);
      await menu(tester, '恢复默认布局');
      expect(width(tester, projectsPane), 238);
      expect(width(tester, approvalsPane), 300);
      expect(store.value, WorkspaceLayout.defaults);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'window shrink and expand retain preferences; medium review and mobile keyboard remain usable',
    (tester) async {
      final store = MemoryLayoutStore(
        value: WorkspaceLayout(leftWidth: 400, rightWidth: 440),
      );
      await fixture(
        tester,
        const Size(1440, 850),
        layoutStore: store,
        messages: history(),
      );
      expect(width(tester, projectsPane), 400);
      expect(width(tester, approvalsPane), 440);
      await tester.enterText(composerFinder, '跨尺寸草稿');
      await tester.pumpAndSettle();
      final scroll = tester
          .widget<ListView>(
            find.byKey(const PageStorageKey('axis-chat-scroll-s1')),
          )
          .controller!;
      scroll.jumpTo(220);
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(1050, 850);
      await tester.pumpAndSettle();
      expect(width(tester, chatPane), greaterThanOrEqualTo(379.99));
      expect(store.saves, isEmpty);
      tester.view.physicalSize = const Size(900, 850);
      await tester.pumpAndSettle();
      expect(approvalsDivider, findsNothing);
      await tester.tap(find.text('审批 (1)'));
      await tester.pumpAndSettle();
      expect(find.text('审批与结果'), findsOneWidget);
      expect(composerFinder, findsNothing);
      await tester.tap(find.text('审批 (1)'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(composerFinder).controller!.text,
        '跨尺寸草稿',
      );
      expect(scroll.position.pixels, closeTo(220, 1));
      tester.view.physicalSize = const Size(720, 650);
      await tester.pumpAndSettle();
      expect(projectsDivider, findsOneWidget);
      expect(width(tester, chatPane), greaterThanOrEqualTo(379.99));
      tester.view.physicalSize = const Size(719, 650);
      await tester.pumpAndSettle();
      expect(projectsDivider, findsNothing);
      tester.view.physicalSize = const Size(390, 500);
      await tester.pumpAndSettle();
      expect(composerFinder, findsOneWidget);
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(projectsDivider, findsNothing);
      expect(approvalsDivider, findsNothing);
      tester.view.viewInsets = const FakeViewPadding(bottom: 420);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(composerFinder, findsOneWidget);
      expect(find.byKey(const ValueKey('send')), findsOneWidget);
      expect(
        tester.widget<TextField>(composerFinder).controller!.text,
        '跨尺寸草稿',
      );
      tester.view.resetViewInsets();
      tester.view.physicalSize = const Size(1440, 850);
      await tester.pumpAndSettle();
      expect(width(tester, projectsPane), 400);
      expect(width(tester, approvalsPane), 440);
      expect(store.saves, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Mac compact review carries into wide inspector with saved sidebar closed, then explicitly closes',
    (tester) async {
      final saved = WorkspaceLayout(
        leftWidth: 260,
        rightWidth: 315,
        rightOpen: false,
      );
      final store = MemoryLayoutStore(value: saved);
      await fixture(
        tester,
        const Size(900, 850),
        integratedMacChrome: true,
        layoutStore: store,
        messages: history(),
      );
      final approval = find.byKey(
        const ValueKey('axis-workspace-approval-toggle'),
      );
      await tester.enterText(composerFinder, '跨面板保留草稿');
      await tester.pumpAndSettle();
      await tester.tap(approval);
      await tester.pumpAndSettle();
      expect(approvalsPane, findsOneWidget);
      expect(approvalsDivider, findsNothing);
      expect(composerFinder, findsNothing);

      tester.view.physicalSize = const Size(1400, 850);
      await tester.pumpAndSettle();
      expect(approvalsPane, findsOneWidget);
      expect(approvalsDivider, findsOneWidget);
      expect(width(tester, approvalsPane), 315);
      expect(width(tester, projectsPane), 260);
      expect(
        tester.widget<TextField>(composerFinder).controller!.text,
        '跨面板保留草稿',
      );
      expect(store.saves, isEmpty);
      expect(store.value, saved);

      // Transient inspector also has a real resizable divider, without granting
      // it a persisted open flag just because it happened to be visible.
      await tester.drag(approvalsDivider, const Offset(-70, 0));
      await tester.pumpAndSettle();
      expect(width(tester, approvalsPane), greaterThan(315));
      expect(store.value!.rightOpen, isFalse);
      final preferredWidth = store.value!.rightWidth;
      final saveCount = store.saves.length;
      tester.view.physicalSize = const Size(760, 700);
      await tester.pumpAndSettle();
      expect(approvalsPane, findsOneWidget);
      expect(composerFinder, findsNothing);
      tester.view.physicalSize = const Size(1400, 850);
      await tester.pumpAndSettle();
      expect(width(tester, approvalsPane), preferredWidth);
      expect(store.saves.length, saveCount);

      await tester.tap(approval);
      await tester.pumpAndSettle();
      expect(approvalsPane, findsNothing);
      expect(store.saves.length, saveCount);
      tester.view.physicalSize = const Size(900, 850);
      await tester.pumpAndSettle();
      expect(approvalsPane, findsNothing);
      expect(
        tester.widget<TextField>(composerFinder).controller!.text,
        '跨面板保留草稿',
      );
      tester.view.physicalSize = const Size(1400, 850);
      await tester.pumpAndSettle();
      expect(approvalsPane, findsNothing);
      expect(store.value!.rightOpen, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Mac saved-open inspector closes both wide pane and prior compact review intent',
    (tester) async {
      final store = MemoryLayoutStore(value: WorkspaceLayout(rightOpen: true));
      await fixture(
        tester,
        const Size(900, 850),
        integratedMacChrome: true,
        layoutStore: store,
      );
      final approval = find.byKey(
        const ValueKey('axis-workspace-approval-toggle'),
      );
      await tester.tap(approval);
      await tester.pumpAndSettle();
      tester.view.physicalSize = const Size(1250, 850);
      await tester.pumpAndSettle();
      expect(approvalsPane, findsOneWidget);
      expect(store.saves, isEmpty);
      // Focus mode hides a carried review transiently, then restores it; no
      // saved sidebar preference is changed until explicit keyboard dismissal.
      Future<void> layoutKey(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
      }

      await layoutKey(LogicalKeyboardKey.digit3);
      expect(approvalsPane, findsNothing);
      expect(store.saves, isEmpty);
      await layoutKey(LogicalKeyboardKey.digit3);
      expect(approvalsPane, findsOneWidget);
      expect(store.saves, isEmpty);
      await layoutKey(LogicalKeyboardKey.digit2);
      expect(approvalsPane, findsNothing);
      expect(store.saves, hasLength(1));
      expect(store.value!.rightOpen, isFalse);
      tester.view.physicalSize = const Size(900, 850);
      await tester.pumpAndSettle();
      expect(approvalsPane, findsNothing);
      expect(composerFinder, findsOneWidget);
      expect(store.saves, hasLength(1));
    },
  );

  testWidgets(
    'keyboard resizing and remount restore persisted width/open state',
    (tester) async {
      final store = MemoryLayoutStore();
      await fixture(tester, const Size(1250, 850), layoutStore: store);
      await tester.tap(projectsDivider);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(width(tester, projectsPane), 254);
      await tester.tap(find.text('审批 (1)'));
      await tester.pumpAndSettle();
      expect(store.value!.rightOpen, isFalse);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await fixture(tester, const Size(1250, 850), layoutStore: store);
      expect(width(tester, projectsPane), 254);
      expect(approvalsPane, findsNothing);
      await tester.tap(find.text('审批 (1)'));
      await tester.pumpAndSettle();
      expect(width(tester, approvalsPane), 300);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'late restore never overwrites user interaction; write failure keeps usable layout',
    (tester) async {
      final delayed = Completer<WorkspaceLayout?>();
      final store = MemoryLayoutStore(delayed: delayed);
      await fixture(tester, const Size(1250, 850), layoutStore: store);
      await tester.drag(projectsDivider, const Offset(90, 0));
      await tester.pumpAndSettle();
      final widthAfter = width(tester, projectsPane);
      delayed.complete(
        WorkspaceLayout(leftWidth: 200, rightWidth: 250, leftOpen: false),
      );
      await tester.pumpAndSettle();
      expect(width(tester, projectsPane), widthAfter);
      store.failSave = true;
      await tester.tap(find.text('审批 (1)'));
      await tester.pumpAndSettle();
      expect(approvalsPane, findsNothing);
      expect(composerFinder, findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('axis-workspace-bottom-settings')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-layout')),
      );
      await tester.pumpAndSettle();
      expect(find.text('布局偏好暂无法保存'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('pending old save finishes before remount load and newer reset', (
    tester,
  ) async {
    final gate = Completer<void>();
    final store = MemoryLayoutStore(firstSaveGate: gate);
    await fixture(tester, const Size(1250, 850), layoutStore: store);
    await tester.drag(projectsDivider, const Offset(90, 0));
    await tester.pumpAndSettle();
    expect(store.started, hasLength(1));
    expect(store.saves, isEmpty);
    final old = store.started.single;
    expect(old.leftWidth, greaterThan(238));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await fixture(tester, const Size(1250, 850), layoutStore: store);
    await menu(tester, '恢复默认布局');
    // Old save, new load and explicit reset are queued in invocation order.
    expect(store.started, hasLength(1));
    gate.complete();
    await tester.pumpAndSettle();
    expect(store.saves, [old, WorkspaceLayout.defaults]);
    expect(store.value, WorkspaceLayout.defaults);
    expect(width(tester, projectsPane), 238);
    expect(width(tester, approvalsPane), 300);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'transient focus permits a late base preference load without showing panels',
    (tester) async {
      final delayed = Completer<WorkspaceLayout?>();
      final store = MemoryLayoutStore(delayed: delayed);
      await fixture(tester, const Size(1250, 850), layoutStore: store);
      await menu(tester, '进入专注模式');
      delayed.complete(
        WorkspaceLayout(leftWidth: 330, rightWidth: 410, leftOpen: false),
      );
      await tester.pumpAndSettle();
      expect(projectsPane, findsNothing);
      expect(approvalsPane, findsNothing);
      await menu(tester, '退出专注模式');
      expect(projectsPane, findsNothing);
      expect(width(tester, approvalsPane), 410);
      expect(store.saves, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'toolbar uses constrained actual width rather than the outer screen width',
    (tester) async {
      await fixture(
        tester,
        const Size(1400, 850),
        allocatedWidth: 700,
        english: true,
      );
      expect(layoutMenu, findsNothing);
      expect(projectsDivider, findsNothing);
      expect(find.text('Approvals'), findsOneWidget);
      expect(composerFinder, findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
