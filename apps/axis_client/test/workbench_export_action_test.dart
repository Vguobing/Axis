// Export button contract only; callback is synthetic and never writes a file.
import 'package:axis_client/mutation_recovery.dart';
import 'package:axis_client/workbench.dart';
import 'package:axis_client/workspace_layout.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Finder get _menu => find.byKey(const ValueKey('axis-workspace-more-menu'));
Finder get _export => find.byKey(const ValueKey('axis-workspace-export-item'));

typedef _View = ({String? selected, bool fresh, bool busy, String scope});
const _initial = (selected: 's1', fresh: true, busy: false, scope: 'scope-1');

class _LayoutStore implements WorkspaceLayoutStore {
  @override
  Future<WorkspaceLayout?> load() async => WorkspaceLayout();
  @override
  Future<void> save(WorkspaceLayout layout) async {}
}

Future<ValueNotifier<_View>> _mount(
  WidgetTester tester, {
  required bool english,
  VoidCallback? export,
  bool developer = false,
  _View initial = _initial,
}) async {
  final view = ValueNotifier<_View>(initial);
  final store = _LayoutStore();
  tester.view.physicalSize = const Size(1050, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(view.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ValueListenableBuilder<_View>(
          valueListenable: view,
          builder: (_, current, _) => AxisWorkbench(
            data: {
              'projects': [
                {'id': 'p1', 'name': 'Project'},
              ],
              'sessions': [
                {
                  'id': 's1',
                  'projectId': 'p1',
                  'title': 'First',
                  'messageCount': 0,
                  'pendingCount': 0,
                },
                {
                  'id': 's2',
                  'projectId': 'p1',
                  'title': 'Second',
                  'messageCount': 0,
                  'pendingCount': 0,
                },
              ],
              'selectedSessionId': current.selected,
              'messages': [],
              'actions': [],
            },
            english: english,
            fresh: current.fresh,
            busy: current.busy,
            admin: true,
            deviceName: 'Synthetic test',
            host: 'Local fixture',
            sequence: 1,
            notice: '',
            historyScope: current.scope,
            layoutStore: store,
            showDeveloperTools: developer,
            onExportConversation: export,
            onSelect: (_) {},
            onCreateProject: (_, _) async => const MutationOutcome.unknown(),
            onCreateSession: (_, _, _) async => const MutationOutcome.unknown(),
            onSend: (_, _, _) async => const MutationOutcome.unknown(),
            onRequestApproval: (_, _) async => const MutationOutcome.unknown(),
            onRefresh: () {},
            onDeveloper: () {},
            approvalTile: (_) => const SizedBox(),
          ),
        ),
      ),
    ),
  );
  // Busy has an indeterminate progress animation; bound the test frames.
  await tester.pump(const Duration(milliseconds: 250));
  return view;
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(_menu);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _choose(WidgetTester tester) async {
  await tester.tap(_export, warnIfMissed: false);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 250));
}

void main() {
  testWidgets('no export callback adds no menu or fake action', (tester) async {
    await _mount(tester, english: true);
    expect(_menu, findsNothing);
    expect(_export, findsNothing);
    await _mount(tester, english: true, developer: true);
    expect(_menu, findsNothing);
    expect(find.text('Connection & developer tools'), findsNothing);
    expect(_export, findsNothing);
  });

  for (final english in [false, true]) {
    testWidgets(
      'supplied export action is visible, bilingual and calls once $english',
      (tester) async {
        final semantics = tester.ensureSemantics();
        var calls = 0;
        await _mount(tester, english: english, export: () => calls++);
        await _openMenu(tester);
        final label = english ? 'Export current conversation' : '导出当前会话';
        expect(find.text(label), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (widget) => widget is Tooltip && widget.message == label,
          ),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel(RegExp(label)), findsWidgets);
        expect(tester.widget<PopupMenuItem<String>>(_export).enabled, isTrue);
        expect(calls, 0);
        await _choose(tester);
        expect(calls, 1);
        await tester.pumpAndSettle();
        expect(_export, findsNothing);
        await tester.pump(const Duration(seconds: 1));
        expect(calls, 1);
        expect(tester.takeException(), isNull);
        semantics.dispose();
      },
    );
  }

  for (final condition in <String, _View>{
    'stale': (selected: 's1', fresh: false, busy: false, scope: 'scope-1'),
    'busy': (selected: 's1', fresh: true, busy: true, scope: 'scope-1'),
    'no-session': (selected: null, fresh: true, busy: false, scope: 'scope-1'),
  }.entries) {
    testWidgets('export disabled on ${condition.key}', (tester) async {
      var calls = 0;
      await _mount(
        tester,
        english: true,
        export: () => calls++,
        initial: condition.value,
      );
      await _openMenu(tester);
      expect(_export, findsOneWidget);
      expect(tester.widget<PopupMenuItem<String>>(_export).enabled, isFalse);
      await _choose(tester);
      expect(calls, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'an open menu cannot export a replacement session or changed scope',
    (tester) async {
      var calls = 0;
      final view = await _mount(tester, english: true, export: () => calls++);
      await _openMenu(tester);
      view.value = (selected: 's2', fresh: true, busy: false, scope: 'scope-1');
      await tester.pump();
      await _choose(tester);
      expect(
        calls,
        0,
        reason: 'a different selected session superseded the menu',
      );
      await _openMenu(tester);
      view.value = (selected: 's2', fresh: true, busy: false, scope: 'scope-2');
      await tester.pump();
      await _choose(tester);
      expect(
        calls,
        0,
        reason: 'same session id on a new host scope is not the same binding',
      );
      await _openMenu(tester);
      view.value = (
        selected: 's2',
        fresh: false,
        busy: false,
        scope: 'scope-2',
      );
      await tester.pump();
      await _choose(tester);
      expect(
        calls,
        0,
        reason: 'an open menu must not bypass fresh-state check',
      );
      view.value = (selected: 's2', fresh: true, busy: false, scope: 'scope-2');
      await tester.pump();
      await _openMenu(tester);
      await _choose(tester);
      expect(calls, 1);
      expect(tester.takeException(), isNull);
    },
  );
}
