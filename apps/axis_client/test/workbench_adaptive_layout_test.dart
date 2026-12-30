// First-use evidence and presentation only. No real host, preference domain,
// network, device, installed application or approval action.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:flutter/rendering.dart';
import 'package:axis_client/mutation_recovery.dart';
import 'package:axis_client/workbench.dart';
import 'package:axis_client/workspace_layout.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class EvidenceStore
    implements WorkspaceLayoutStore, WorkspaceLayoutEvidenceStore {
  EvidenceStore({
    this.initial = const WorkspaceLayoutReadEvidence.absent(),
    this.gate,
  });
  final WorkspaceLayoutReadEvidence initial;
  final Completer<WorkspaceLayoutReadEvidence>? gate;
  final saves = <WorkspaceLayout>[];
  @override
  Future<WorkspaceLayout?> load() async =>
      throw StateError('Evidence path only');
  @override
  Future<WorkspaceLayoutReadEvidence> loadEvidence() async =>
      gate == null ? initial : gate!.future;
  @override
  Future<void> save(WorkspaceLayout layout) async {
    saves.add(layout);
  }
}

class LegacyStore implements WorkspaceLayoutStore {
  final saves = <WorkspaceLayout>[];
  @override
  Future<WorkspaceLayout?> load() async => null;
  @override
  Future<void> save(WorkspaceLayout layout) async {
    saves.add(layout);
  }
}

Finder get inspector => find.byKey(const ValueKey('axis-approvals-pane'));
Finder get toggle =>
    find.byKey(const ValueKey('axis-workspace-approval-toggle'));
Finder get composer => find.byKey(const ValueKey('composer'));
Finder get projectBadge => find.byKey(const ValueKey('workspace-project-p2'));

class Fixture {
  Fixture(
    this.store, {
    this.fresh = true,
    this.busy = false,
    this.allowed = true,
    this.integrated = true,
    this.admin = true,
    this.currentCount = 0,
    this.otherCount = 0,
    this.actions = const [],
    this.unconfirmed = const {},
    this.visual = false,
    this.english = false,
  });
  final WorkspaceLayoutStore store;
  final bool visual, english;
  final screenshotKey = GlobalKey();
  bool fresh, busy, allowed, integrated, admin;
  Object? currentCount, otherCount;
  List<Json> actions;
  Set<String> unconfirmed;
  final revision = ValueNotifier(0);
  int selectedCalls = 0, mutations = 0;
  void revise() => revision.value++;
  void pending() {
    currentCount = 1;
    actions = [
      {'id': 'a1', 'sessionId': 's1', 'status': 'pending'},
    ];
    revise();
  }

  String tr(String zh, String en) => english ? en : zh;
  Future<void> screenshot(WidgetTester tester, String name) async {
    const dir = String.fromEnvironment('AXIS_ADAPTIVE_QA_DIR');
    if (dir.isEmpty) return;
    await tester.runAsync(() async {
      final image =
          await (screenshotKey.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(dir).create(recursive: true);
      await File('$dir/$name.png').writeAsBytes(png!.buffer.asUint8List());
      image.dispose();
    });
  }

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = english
        ? const Size(1050, 760)
        : const Size(1250, 850);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ThemeData? theme;
    if (visual) {
      theme = AxisTheme.create(english ? Brightness.light : Brightness.dark);
      const dir = String.fromEnvironment('AXIS_ADAPTIVE_QA_DIR');
      if (dir.isNotEmpty) {
        await tester.runAsync(() async {
          final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
          if (await font.exists()) {
            await (FontLoader(
              'AxisAdaptiveQA',
            )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
            theme = theme!.copyWith(
              textTheme: theme!.textTheme.apply(fontFamily: 'AxisAdaptiveQA'),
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
    }
    await tester.pumpWidget(
      RepaintBoundary(
        key: screenshotKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: revision,
              builder: (_, seq, _) => AxisWorkbench(
                data: {
                  'projects': [
                    {
                      'id': 'p1',
                      'name': visual
                          ? tr('产品设计工作室', 'Product design studio')
                          : '当前项目',
                    },
                    {
                      'id': 'p2',
                      'name': visual ? tr('知识整理', 'Knowledge base') : '另一个项目',
                    },
                  ],
                  'sessions': [
                    {
                      'id': 's1',
                      'projectId': 'p1',
                      'title': visual
                          ? tr('工作台设计与体验', 'Workspace design & experience')
                          : '会话 A',
                      'messageCount': visual ? 3 : 30,
                      'pendingCount': currentCount,
                    },
                    {
                      'id': 's2',
                      'projectId': 'p2',
                      'title': visual ? tr('资料整理', 'Research notes') : '会话 B',
                      'messageCount': 0,
                      'pendingCount': otherCount,
                    },
                  ],
                  'selectedSessionId': 's1',
                  'messages': [
                    if (visual) ...[
                      {
                        'id': 'v1',
                        'role': 'assistant',
                        'body': tr(
                          '我们先梳理产品目标，再选择需要处理的任务。',
                          'First, clarify the product goal, then select the task to work on.',
                        ),
                        'createdAt': 1700000000000,
                      },
                      {
                        'id': 'v2',
                        'role': 'user',
                        'body': tr(
                          '让主要会话更专注，审批在需要时再展开。',
                          'Keep the conversation focused; reveal approvals when needed.',
                        ),
                        'createdAt': 1700000060000,
                      },
                      {
                        'id': 'v3',
                        'role': 'assistant',
                        'body': tr(
                          '可以保留现有项目、对话和审批，不把空面板当成工作的中心。',
                          'We can retain projects, conversations and approval records without making empty panels the focus.',
                        ),
                        'createdAt': 1700000120000,
                      },
                    ] else
                      for (var i = 0; i < 30; i++)
                        {
                          'id': 'm-$i',
                          'role': 'assistant',
                          'body': '合成消息 $i ${'保持阅读位置 ' * 8}',
                        },
                  ],
                  'actions': actions,
                },
                english: english,
                fresh: fresh,
                busy: busy,
                admin: admin,
                mutationsAllowed: allowed,
                integratedMacChrome: integrated,
                unconfirmedDecisionIds: unconfirmed,
                deviceName: 'Synthetic',
                host: 'Local fixture',
                sequence: seq,
                notice: '',
                layoutStore: store,
                onSelect: (_) => selectedCalls++,
                onCreateProject: (_, _) async {
                  mutations++;
                  return const MutationOutcome.unknown();
                },
                onCreateSession: (_, _, _) async {
                  mutations++;
                  return const MutationOutcome.unknown();
                },
                onSend: (_, _, _) async {
                  mutations++;
                  return const MutationOutcome.unknown();
                },
                onRequestApproval: (_, _) async {
                  mutations++;
                  return const MutationOutcome.unknown();
                },
                onRefresh: () {},
                onDeveloper: () {},
                approvalTile: (_) => Text(tr('合成审批', 'Synthetic approval')),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    revision.dispose();
  }
}

Future<void> focusByTab(WidgetTester tester, Key key) async {
  bool ownsFocus() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    if (ctx.widget.key == key) return true;
    bool found = false;
    ctx.visitAncestorElements((e) {
      if (e.widget.key == key) {
        found = true;
        return false;
      }
      return true;
    });
    return found;
  }

  for (var i = 0; i < 45; i++) {
    if (ownsFocus()) return;
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  expect(
    ownsFocus(),
    isTrue,
    reason: 'Approval toolbar must be keyboard reachable',
  );
}

void main() {
  testWidgets(
    'visual: real first-use, engaged pending, saved and legacy layouts',
    (tester) async {
      final first = Fixture(EvidenceStore(), visual: true);
      await first.mount(tester);
      await tester.pumpAndSettle();
      expect(inspector, findsNothing);
      await first.screenshot(tester, 'first-use-two-column-dark-zh');
      await tester.tap(composer);
      await tester.enterText(composer, '我正在整理当前会话…');
      await tester.pump();
      first.otherCount = 2;
      first.pending();
      await tester.pumpAndSettle();
      expect(inspector, findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('axis-workspace-approval-toggle')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      await first.screenshot(tester, 'pending-engaged-dark-zh');
      await first.dispose(tester);
      final old = Fixture(LegacyStore(), visual: true, english: true);
      await old.mount(tester);
      await tester.pumpAndSettle();
      expect(inspector, findsOneWidget);
      await old.screenshot(tester, 'legacy-unknown-three-column-light-en');
      await old.dispose(tester);
      final saved = Fixture(
        EvidenceStore(
          initial: WorkspaceLayoutReadEvidence.saved(
            WorkspaceLayout(leftWidth: 280, rightWidth: 340),
          ),
        ),
        visual: true,
        english: true,
      );
      await saved.mount(tester);
      await tester.pumpAndSettle();
      expect(inspector, findsOneWidget);
      await saved.screenshot(tester, 'saved-three-column-light-en');
      await saved.dispose(tester);
    },
  );

  testWidgets(
    'affirmative absent + fresh zero enters chat-first; keyboard reopen persists only explicit layout',
    (tester) async {
      final store = EvidenceStore(), f = Fixture(store);
      await f.mount(tester);
      expect(inspector, findsNothing);
      expect(toggle, findsOneWidget);
      expect(store.saves, isEmpty);
      await focusByTab(
        tester,
        const ValueKey('axis-workspace-approval-toggle'),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(inspector, findsOneWidget);
      expect(store.saves.single.rightOpen, true);
      final key = find.byKey(const ValueKey('axis-approvals-divider'));
      await tester.drag(key, const Offset(-64, 0));
      await tester.pumpAndSettle();
      expect(store.saves.last.rightWidth, greaterThan(300));
      final saves = store.saves.length;
      tester.view.physicalSize = const Size(900, 650);
      await tester.pumpAndSettle();
      expect(inspector, findsNothing);
      tester.view.physicalSize = const Size(1250, 850);
      await tester.pumpAndSettle();
      expect(inspector, findsOneWidget);
      expect(store.saves.length, saves);
      expect(f.mutations, 0);
      expect(f.selectedCalls, 0);
      await f.dispose(tester);
    },
  );
  for (final open in [true, false]) {
    testWidgets(
      'saved inspector state and widths remain authoritative ($open)',
      (tester) async {
        final val = WorkspaceLayout(
              leftWidth: 330,
              rightWidth: 360,
              rightOpen: open,
            ),
            store = EvidenceStore(
              initial: WorkspaceLayoutReadEvidence.saved(val),
            ),
            f = Fixture(store);
        await f.mount(tester);
        expect(inspector, open ? findsOneWidget : findsNothing);
        expect(
          tester
              .getSize(find.byKey(const ValueKey('axis-projects-pane')))
              .width,
          330,
        );
        if (open) expect(tester.getSize(inspector).width, 360);
        expect(store.saves, isEmpty);
        await f.dispose(tester);
      },
    );
  }
  for (final kind in [
    'unavailable',
    'legacy',
    'stale',
    'pending',
    'other-project',
    'unknown-count',
    'unknown-action',
    'unconfirmed',
    'blocked',
    'nonmac',
    'notadmin',
  ]) {
    testWidgets('no auto collapse for $kind', (tester) async {
      final store = kind == 'legacy'
          ? LegacyStore()
          : EvidenceStore(
              initial: kind == 'unavailable'
                  ? const WorkspaceLayoutReadEvidence.unavailable()
                  : const WorkspaceLayoutReadEvidence.absent(),
            );
      final f = Fixture(
        store,
        fresh: kind != 'stale',
        allowed: kind != 'blocked',
        integrated: kind != 'nonmac',
        admin: kind != 'notadmin',
        currentCount: kind == 'pending'
            ? 1
            : kind == 'unknown-count'
            ? null
            : 0,
        otherCount: kind == 'other-project' ? 2 : 0,
        actions: kind == 'pending'
            ? [
                {'id': 'a', 'sessionId': 's1', 'status': 'pending'},
              ]
            : kind == 'unknown-action'
            ? [
                {'id': 'a', 'sessionId': 's1', 'status': 'unknown'},
              ]
            : [],
        unconfirmed: kind == 'unconfirmed' ? {'a'} : {},
      );
      await f.mount(tester);
      expect(inspector, findsOneWidget);
      if (kind == 'other-project') {
        expect(
          find.descendant(of: projectBadge, matching: find.text('2')),
          findsOneWidget,
        );
      }
      if (kind == 'stale') {
        expect(find.text('审批待核实 · 上次 0'), findsOneWidget);
      }
      expect(f.mutations, 0);
      await f.dispose(tester);
    });
  }
  testWidgets(
    'busy connect can settle within initial window; never persist default',
    (tester) async {
      final store = EvidenceStore(),
          f = Fixture(store, busy: true, allowed: false);
      await f.mount(tester);
      expect(inspector, findsOneWidget);
      f.busy = false;
      f.allowed = true;
      f.revise();
      await tester.pump();
      expect(inspector, findsNothing);
      expect(store.saves, isEmpty);
      await f.dispose(tester);
    },
  );
  for (final activity in ['typing', 'scroll', 'keyboard', 'slow']) {
    testWidgets('late absent evidence never closes while $activity', (
      tester,
    ) async {
      final gate = Completer<WorkspaceLayoutReadEvidence>(),
          store = EvidenceStore(gate: gate),
          f = Fixture(store);
      await f.mount(tester);
      expect(inspector, findsOneWidget);
      if (activity == 'typing') {
        await tester.tap(composer);
        await tester.enterText(composer, '草稿不丢');
        await tester.pump();
      } else if (activity == 'scroll') {
        await tester.drag(
          find.byKey(const PageStorageKey('axis-chat-scroll-s1')),
          const Offset(0, 180),
        );
        await tester.pump();
      } else if (activity == 'keyboard') {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      } else {
        await tester.pump(const Duration(milliseconds: 600));
      }
      gate.complete(const WorkspaceLayoutReadEvidence.absent());
      await tester.pumpAndSettle();
      expect(inspector, findsOneWidget);
      expect(store.saves, isEmpty);
      if (activity == 'typing') {
        expect(tester.widget<TextField>(composer).controller!.text, '草稿不丢');
      }
      await f.dispose(tester);
    });
  }
  testWidgets(
    'explicit resize/toggle wins against delayed saved or absent evidence',
    (tester) async {
      final gate = Completer<WorkspaceLayoutReadEvidence>(),
          store = EvidenceStore(gate: gate),
          f = Fixture(store);
      await f.mount(tester);
      await tester.tap(toggle);
      await tester.pump();
      expect(inspector, findsNothing);
      gate.complete(
        WorkspaceLayoutReadEvidence.saved(
          WorkspaceLayout(rightOpen: true, leftWidth: 330),
        ),
      );
      await tester.pumpAndSettle();
      expect(inspector, findsNothing);
      expect(store.saves.single.rightOpen, false);
      await f.dispose(tester);
    },
  );
  testWidgets(
    'saved collapsed preference never overridden even with verified pending',
    (tester) async {
      final store = EvidenceStore(
        initial: WorkspaceLayoutReadEvidence.saved(
          WorkspaceLayout(rightOpen: false, rightWidth: 410),
        ),
      );
      final f = Fixture(
        store,
        currentCount: 1,
        actions: [
          {'id': 'a1', 'sessionId': 's1', 'status': 'pending'},
        ],
      );
      await f.mount(tester);
      expect(inspector, findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('axis-workspace-approval-toggle')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      expect(store.saves, isEmpty);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.getSize(inspector).width, 410);
      expect(store.saves.single.rightOpen, true);
      await f.dispose(tester);
    },
  );
  testWidgets('delayed absent does not overwrite explicit splitter resize', (
    tester,
  ) async {
    final gate = Completer<WorkspaceLayoutReadEvidence>(),
        store = EvidenceStore(gate: gate),
        f = Fixture(store);
    await f.mount(tester);
    await tester.drag(
      find.byKey(const ValueKey('axis-projects-divider')),
      const Offset(60, 0),
    );
    await tester.pump();
    gate.complete(const WorkspaceLayoutReadEvidence.absent());
    await tester.pumpAndSettle();
    expect(inspector, findsOneWidget);
    expect(store.saves.single.leftWidth, greaterThan(238));
    expect(store.saves.single.rightOpen, true);
    await f.dispose(tester);
  });
  testWidgets(
    'late pending during passive reading never reflows; other projects carry last known badges',
    (tester) async {
      final store = EvidenceStore(), f = Fixture(store);
      await f.mount(tester);
      expect(inspector, findsNothing);
      await tester.pump(const Duration(milliseconds: 600));
      final scroll = tester
          .widget<ListView>(
            find.byKey(const PageStorageKey('axis-chat-scroll-s1')),
          )
          .controller!;
      scroll.jumpTo(180);
      await tester.pump();
      final pixels = scroll.position.pixels;
      f.pending();
      await tester.pumpAndSettle();
      expect(inspector, findsNothing);
      expect(scroll.position.pixels, closeTo(pixels, 0.1));
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('axis-workspace-approval-toggle')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      f.fresh = false;
      f.otherCount = 2;
      f.revise();
      await tester.pumpAndSettle();
      expect(inspector, findsNothing);
      expect(
        find.descendant(of: projectBadge, matching: find.text('2')),
        findsOneWidget,
      );
      expect(find.text('审批待核实 · 上次 1'), findsOneWidget);
      expect(store.saves, isEmpty);
      await f.dispose(tester);
    },
  );
  testWidgets(
    'verified pending arrives before engagement: reveal once, never auto close/write',
    (tester) async {
      final store = EvidenceStore(), f = Fixture(store);
      await f.mount(tester);
      expect(inspector, findsNothing);
      f.pending();
      await tester.pump();
      expect(inspector, findsOneWidget);
      f.currentCount = 0;
      f.actions = [];
      f.revise();
      await tester.pump();
      expect(inspector, findsOneWidget);
      expect(store.saves, isEmpty);
      expect(f.selectedCalls, 0);
      await f.dispose(tester);
    },
  );
  testWidgets(
    'pending while typing keeps stable layout/draft/focus and visible actual count',
    (tester) async {
      final store = EvidenceStore(), f = Fixture(store);
      await f.mount(tester);
      expect(inspector, findsNothing);
      await tester.tap(composer);
      await tester.enterText(composer, '原草稿');
      await tester.pump();
      final controller = tester.widget<TextField>(composer).controller;
      final before = tester.getRect(composer);
      f.pending();
      await tester.pumpAndSettle();
      expect(inspector, findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('axis-workspace-approval-toggle')),
          matching: find.text('1'),
        ),
        findsOneWidget,
      );
      expect(tester.getRect(composer), before);
      expect(tester.widget<TextField>(composer).controller, same(controller));
      expect(controller!.text, '原草稿');
      expect(tester.widget<TextField>(composer).focusNode!.hasFocus, true);
      expect(store.saves, isEmpty);
      expect(f.selectedCalls, 0);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(inspector, findsOneWidget);
      expect(tester.widget<TextField>(composer).controller!.text, '原草稿');
      expect(store.saves.single.rightOpen, true);
      await f.dispose(tester);
    },
  );
}
