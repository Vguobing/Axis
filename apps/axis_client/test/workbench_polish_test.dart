// Bilingual appearance checks using synthetic fixture data only.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/mutation_recovery.dart';
import 'package:axis_client/workbench.dart';
import 'package:axis_client/workspace_layout.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _LayoutStore implements WorkspaceLayoutStore {
  _LayoutStore(this.layout);
  WorkspaceLayout layout;
  @override
  Future<WorkspaceLayout?> load() async => layout;
  @override
  Future<void> save(WorkspaceLayout layout) async => this.layout = layout;
}

const _qaDir = String.fromEnvironment('AXIS_POLISH_QA_DIR');
const _search = ValueKey('workspace-search');
const _loadOlder = ValueKey('load-older-history');

Json _message(int i, bool english) => {
  'seq': i,
  'id': 'message-$i',
  'sessionId': 's1',
  'role': i.isEven ? 'assistant' : 'user',
  'body': i.isEven
      ? (english
            ? 'Local demonstration: your message has been saved to this conversation. This fixed reply does not call any AI model.'
            : '本地演练回执：主机已保存你的消息。这条固定文本没有调用 AI 模型。')
      : (english ? 'Review the next project step.' : '检查这个项目的下一步。'),
  'createdAt': 1700000000000,
  'actionId': null,
};

String _project(bool english) => english ? 'Product practice' : '产品练习';

Future<ThemeData> _theme(WidgetTester tester, Brightness brightness) async {
  var theme = AxisTheme.create(brightness);
  if (_qaDir.isNotEmpty) {
    await tester.runAsync(() async {
      // Use an existing system font solely for legible QA preview pixels.
      // No font is distributed or copied into the application.
      final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
      if (await font.exists()) {
        final loader = FontLoader('AxisPolishQA')
          ..addFont(font.readAsBytes().then(ByteData.sublistView));
        await loader.load();
        theme = theme.copyWith(
          textTheme: theme.textTheme.apply(fontFamily: 'AxisPolishQA'),
        );
      }
      final icon = File(
        'build/macos/Build/Products/Debug/Axis.app/Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
      );
      if (await icon.exists()) {
        final loader = FontLoader('MaterialIcons')
          ..addFont(icon.readAsBytes().then(ByteData.sublistView));
        await loader.load();
      }
    });
  }
  return theme;
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String name) async {
  if (_qaDir.isEmpty) return;
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_qaDir).create(recursive: true);
      await File('$_qaDir/$name.png').writeAsBytes(png!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

Future<GlobalKey> _mount(
  WidgetTester tester, {
  required Size size,
  required bool english,
  required Brightness brightness,
  required WorkspaceLayout layout,
  bool local = true,
  LoadOlderHistory? load,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final key = GlobalKey();
  final theme = await _theme(tester, brightness);
  await tester.pumpWidget(
    RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme,
        home: Scaffold(
          body: AxisWorkbench(
            data: {
              'projects': [
                {'id': 'p1', 'name': _project(english)},
                {'id': 'p2', 'name': english ? 'Knowledge' : '知识整理'},
              ],
              'sessions': [
                {
                  'id': 's1',
                  'projectId': 'p1',
                  'title': english ? 'Structure review' : '项目结构审核',
                  'messageCount': 150,
                  'pendingCount': 0,
                },
                {
                  'id': 's2',
                  'projectId': 'p2',
                  'title': english ? 'Study notes' : '学习笔记',
                  'messageCount': 0,
                  'pendingCount': 0,
                },
              ],
              'selectedSessionId': 's1',
              'messages': [
                for (int i = 51; i <= 150; i++) _message(i, english),
              ],
              'actions': [],
            },
            english: english,
            fresh: true,
            busy: false,
            admin: true,
            deviceName: 'Synthetic QA',
            host: 'Local fixture',
            sequence: 1,
            notice: '',
            layoutStore: _LayoutStore(layout),
            historyScope: 'synthetic-history-fixture',
            onLoadOlder: local
                ? load ??
                      (session, before, limit) async => AxisHistoryPage.parse(
                        {
                          'sessionId': session,
                          'messages': [
                            for (int i = 1; i <= 50; i++) _message(i, english),
                          ],
                          'hasMore': false,
                          'nextBeforeSeq': null,
                        },
                        session,
                        before,
                        limit,
                      )
                : null,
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
  await tester.pumpAndSettle();
  return key;
}

void main() {
  testWidgets(
    'English search is short at minimum pane width, accessible and real',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final key = await _mount(
        tester,
        size: const Size(920, 760),
        english: true,
        brightness: Brightness.light,
        layout: WorkspaceLayout(leftWidth: WorkspaceLayout.minLeft),
      );
      final field = find.byKey(_search);
      expect(tester.widget<TextField>(field).decoration!.hintText, 'Search');
      expect(
        find.bySemanticsLabel(RegExp('Search projects or conversations')),
        findsWidgets,
      );
      expect(
        find.ancestor(
          of: field,
          matching: find.byWidgetPredicate(
            (w) =>
                w is Tooltip && w.message == 'Search projects or conversations',
          ),
        ),
        findsOneWidget,
      );
      expect(tester.getSize(field).width, lessThan(190));
      final hint = tester.renderObject<RenderParagraph>(find.text('Search'));
      expect(hint.didExceedMaxLines, false);
      await _capture(tester, key, 'english-narrow-light');
      await tester.enterText(field, 'Knowledge');
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const PageStorageKey('axis-project-list-scroll')),
          matching: find.text('Knowledge'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const PageStorageKey('axis-project-list-scroll')),
          matching: find.text('Product practice'),
        ),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('clear-workspace-search')));
      await tester.pumpAndSettle();
      expect(find.text('Product practice'), findsWidgets);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );

  testWidgets('history status wraps fully in minimum conversation width', (
    tester,
  ) async {
    int calls = 0;
    final key = await _mount(
      tester,
      size: const Size(1050, 800),
      english: true,
      brightness: Brightness.dark,
      layout: WorkspaceLayout(leftWidth: 420, rightWidth: 480),
      load: (_, _, _) async {
        calls++;
        throw const FormatException('Synthetic bad page');
      },
    );
    final label = find.textContaining('100 / 150 messages');
    final load = find.byKey(_loadOlder);
    expect(label, findsOneWidget);
    expect(tester.widget<Text>(label).maxLines, isNull);
    expect(
      tester.getRect(load).top,
      greaterThanOrEqualTo(tester.getRect(label).bottom),
    );
    await tester.tap(load);
    await tester.pumpAndSettle();
    expect(calls, 1);
    final failure = find.textContaining('History request failed');
    expect(failure, findsOneWidget);
    expect(tester.widget<Text>(failure).maxLines, isNull);
    expect(
      tester.renderObject<RenderParagraph>(failure).didExceedMaxLines,
      false,
    );
    expect(tester.widget<TextButton>(load).onPressed, isNotNull);
    await _capture(tester, key, 'english-min-chat-dark');
    expect(tester.takeException(), isNull);
  });

  testWidgets('wide desktop keeps history action aligned on the same row', (
    tester,
  ) async {
    final key = await _mount(
      tester,
      size: const Size(1250, 850),
      english: false,
      brightness: Brightness.dark,
      layout: WorkspaceLayout(),
    );
    final label = find.textContaining('100 / 150 条消息');
    final load = find.byKey(_loadOlder);
    expect(label, findsOneWidget);
    expect(tester.getCenter(load).dy, closeTo(tester.getCenter(label).dy, 1));
    await _capture(tester, key, 'chinese-wide-dark');
    await tester.tap(load);
    await tester.pumpAndSettle();
    expect(find.textContaining('150 / 150 条消息'), findsOneWidget);
    expect(load, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Chinese handheld has honest remote history and full search name',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final key = await _mount(
        tester,
        size: const Size(390, 844),
        english: false,
        brightness: Brightness.light,
        layout: WorkspaceLayout(),
        local: false,
      );
      expect(find.textContaining('显示最新 100 条消息'), findsOneWidget);
      expect(find.byKey(_loadOlder), findsNothing);
      await _capture(tester, key, 'chinese-phone-chat-light');
      await tester.tap(find.text('项目').last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byKey(_search)).decoration!.hintText,
        '搜索',
      );
      expect(find.bySemanticsLabel(RegExp('搜索项目或会话')), findsWidgets);
      await _capture(tester, key, 'chinese-phone-search-light');
      expect(tester.takeException(), isNull);
      semantics.dispose();
    },
  );
}
