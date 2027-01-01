// Synthetic snapshot-only search UX tests. No host/device/runtime actions.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/mutation_recovery.dart';
import 'package:axis_client/workbench.dart';
import 'package:axis_client/workspace_layout.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _qaDir = String.fromEnvironment('AXIS_SEARCH_QA_DIR');
Finder _key(String value) => find.byKey(ValueKey(value));
Finder get _search => _key('workspace-search');

class _LayoutStore implements WorkspaceLayoutStore {
  @override
  Future<WorkspaceLayout?> load() async => WorkspaceLayout(leftWidth: 200);
  @override
  Future<void> save(WorkspaceLayout layout) async {}
}

class _Fixture {
  final selected = ValueNotifier<String>('s1');
  final calls = <String>[];
  final capture = GlobalKey();
}

Future<_Fixture> _mount(
  WidgetTester tester, {
  bool english = true,
  bool busy = false,
  bool fresh = true,
  Size size = const Size(1050, 760),
}) async {
  final f = _Fixture();
  var theme = AxisTheme.create(english ? Brightness.light : Brightness.dark);
  if (_qaDir.isNotEmpty) {
    await tester.runAsync(() async {
      final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
      if (await font.exists()) {
        final loader = FontLoader('AxisSearchQA')
          ..addFont(font.readAsBytes().then(ByteData.sublistView));
        await loader.load();
        theme = theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'AxisSearchQA'),
        );
      }
      final icon = File(
        'build/macos/Build/Products/Debug/Axis.app/Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
      );
      if (await icon.exists()) {
        await (FontLoader(
          'MaterialIcons',
        )..addFont(icon.readAsBytes().then(ByteData.sublistView))).load();
      }
    });
  }
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(f.selected.dispose);
  final store = _LayoutStore();
  await tester.pumpWidget(
    RepaintBoundary(
      key: f.capture,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        home: Scaffold(
          body: ValueListenableBuilder<String>(
            valueListenable: f.selected,
            builder: (_, selected, _) => AxisWorkbench(
              data: {
                'projects': [
                  {'id': 'p1', 'name': english ? 'Product design' : '产品设计'},
                  {'id': 'p2', 'name': english ? 'Knowledge library' : '知识整理'},
                  {'id': 'p3', 'name': english ? 'Archive folder' : '归档目录'},
                ],
                'sessions': [
                  {
                    'id': 's1',
                    'projectId': 'p1',
                    'title': english ? 'Initial chat' : '初始会话',
                    'messageCount': 0,
                    'pendingCount': 0,
                  },
                  {
                    'id': 's2',
                    'projectId': 'p1',
                    'title': english ? 'Roadmap review' : '路线审查',
                    'messageCount': 0,
                    'pendingCount': 0,
                  },
                  {
                    'id': 's3',
                    'projectId': 'p2',
                    'title': english ? 'Unrelated draft' : '无关草稿',
                    'messageCount': 0,
                    'pendingCount': 0,
                  },
                  {
                    'id': 's4',
                    'projectId': 'p2',
                    'title': english ? 'Roadmap review' : '路线审查',
                    'messageCount': 0,
                    'pendingCount': 0,
                  },
                ],
                'selectedSessionId': selected,
                'messages': [],
                'actions': [],
              },
              english: english,
              fresh: fresh,
              busy: busy,
              admin: true,
              deviceName: 'Synthetic QA',
              host: 'Local fixture',
              sequence: 1,
              notice: '',
              layoutStore: store,
              onSelect: (id) {
                f.calls.add(id);
                f.selected.value = id;
              },
              onCreateProject: (_, _) async => const MutationOutcome.unknown(),
              onCreateSession: (_, _, _) async =>
                  const MutationOutcome.unknown(),
              onSend: (_, _, _) async => const MutationOutcome.unknown(),
              onRequestApproval: (_, _) async =>
                  const MutationOutcome.unknown(),
              onRefresh: () {},
              onDeveloper: () {},
              approvalTile: (_) => const SizedBox(),
            ),
          ),
        ),
      ),
    ),
  );
  if (busy) {
    await tester.pump(const Duration(milliseconds: 250));
  } else {
    await tester.pumpAndSettle();
  }
  return f;
}

Future<void> _capture(
  WidgetTester tester,
  _Fixture fixture,
  String name,
) async {
  if (_qaDir.isEmpty) return;
  await tester.runAsync(() async {
    final boundary =
        fixture.capture.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_qaDir).create(recursive: true);
      await File('$_qaDir/$name.png').writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<void> _type(WidgetTester tester, String query) async {
  await tester.enterText(_search, query);
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String id) async {
  await tester.ensureVisible(_key(id));
  await tester.tap(_key(id));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'global duplicate session titles have owner context and exact selection',
    (tester) async {
      final f = await _mount(tester);
      await _type(tester, ' REVIEW ');
      expect(find.text('Matching chats'), findsOneWidget);
      expect(_key('workspace-session-s2'), findsOneWidget);
      expect(_key('workspace-session-s4'), findsOneWidget);
      expect(_key('workspace-session-s1'), findsNothing);
      expect(_key('workspace-session-s3'), findsNothing);
      expect(find.text('In Product design'), findsOneWidget);
      expect(find.text('In Knowledge library'), findsOneWidget);
      expect(_key('create-demo-session'), findsNothing);
      expect(f.calls, isEmpty, reason: 'search does not navigate on typing');
      await _capture(tester, f, 'search-desktop-light');

      // The second project's first stored session is unrelated; select the
      // matching descendant, never the first unrelated row.
      await _tap(tester, 'workspace-project-p2');
      expect(f.calls, ['s4']);
      expect(f.selected.value, 's4');
      await _tap(tester, 'workspace-session-s2');
      expect(f.calls, ['s4', 's2']);
      expect(f.selected.value, 's2');

      await tester.tap(_search);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(_search).controller!.text, isEmpty);
      expect(tester.widget<TextField>(_search).focusNode!.hasFocus, isTrue);
      expect(f.calls, [
        's4',
        's2',
      ], reason: 'clearing search is not navigation');
      expect(f.selected.value, 's2');
      expect(_key('workspace-session-s1'), findsOneWidget);
      expect(_key('workspace-session-s2'), findsOneWidget);
      expect(_key('workspace-session-s4'), findsNothing);
      expect(_key('create-demo-session'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Mac shortcut hint, clear whitespace and respect IME composition',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final f = await _mount(tester, english: false);
      expect(_key('workspace-search-shortcut'), findsOneWidget);
      await _type(tester, '   ');
      expect(_key('clear-workspace-search'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(_search).controller!.text, isEmpty);
      const composed = TextEditingValue(
        text: '中文',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      );
      tester.testTextInput.updateEditingValue(composed);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(_search).controller!.value, composed);
      tester.testTextInput.updateEditingValue(
        composed.copyWith(composing: TextRange.empty),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(_search).controller!.text, isEmpty);
      expect(_key('workspace-search-shortcut'), findsOneWidget);
      expect(f.calls, isEmpty);
      await _type(tester, '路线');
      expect(find.text('项目 · 产品设计'), findsOneWidget);
      expect(find.text('项目 · 知识整理'), findsOneWidget);
      await _capture(tester, f, 'search-desktop-dark');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'project-name filtering is global; truthful empty states do not select',
    (tester) async {
      final f = await _mount(tester);
      await _type(tester, 'knowledge');
      expect(_key('workspace-session-s3'), findsOneWidget);
      expect(_key('workspace-session-s4'), findsOneWidget);
      expect(_key('workspace-session-s1'), findsNothing);
      await _type(tester, 'not a matching term');
      expect(find.text('No matching projects or chats'), findsOneWidget);
      expect(find.text('No matching conversations'), findsNothing);
      await _type(tester, 'archive');
      expect(_key('workspace-project-p3'), findsOneWidget);
      expect(find.text('No matching conversations'), findsOneWidget);
      await _tap(tester, 'workspace-project-p3');
      expect(f.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  for (final (width, english) in [
    (1250.0, false),
    (975.0, true),
    (320.0, false),
  ]) {
    testWidgets('unique Mac search Return action at $width', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final semantics = tester.ensureSemantics();

      final f = await _mount(tester, english: english, size: Size(width, 760));
      // Compact layouts may start in chat; Cmd+F explicitly opens navigation.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      await _type(tester, english ? 'Roadmap' : '路线');
      expect(_key('workspace-search-return-hint'), findsNothing);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(f.calls, isEmpty);
      await _type(tester, english ? 'Unrelated draft' : '无关草稿');
      expect(_key('workspace-search-return-hint'), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          english
              ? 'Press Return to open the only matching conversation'
              : '按回车打开唯一匹配会话',
        ),
        findsOneWidget,
      );
      await _capture(tester, f, 'search-return-${width.toInt()}');
      final value = tester.widget<TextField>(_search).controller!.value;
      tester.testTextInput.updateEditingValue(
        value.copyWith(composing: TextRange(start: 0, end: value.text.length)),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(f.calls, isEmpty);
      tester.testTextInput.updateEditingValue(
        value.copyWith(composing: TextRange.empty),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(f.calls, ['s3']);
      expect(f.selected.value, 's3');
      semantics.dispose();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('uncertain create locks unique Return navigation', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final f = await _mount(tester, english: false);
    await tester.tap(_key('create-demo-project'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      '合成新项目',
    );
    await tester.tap(find.widgetWithText(FilledButton, '创建'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请求结果未知'), findsWidgets);
    await _type(tester, '无关草稿');
    expect(_key('workspace-search-return-hint'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(f.calls, isEmpty);
  });

  testWidgets('read-only stale/busy snapshots still filter, cannot navigate', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final f = await _mount(tester, fresh: false, busy: true);
    // Busy renders an indeterminate spinner: drive bounded frames instead
    // of waiting for a continuous animation to settle.
    await tester.enterText(_search, 'review');
    await tester.pump(const Duration(milliseconds: 250));
    expect(_key('workspace-session-s4'), findsOneWidget);
    await tester.enterText(_search, 'Unrelated');
    await tester.pump(const Duration(milliseconds: 250));
    expect(_key('workspace-search-return-hint'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 250));
    expect(f.calls, isEmpty);
    await tester.enterText(_search, 'review');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(_key('workspace-session-s4'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(_key('workspace-project-p2'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 250));
    expect(f.calls, isEmpty);
    expect(f.selected.value, 's1');
    expect(tester.takeException(), isNull);
  });
}
