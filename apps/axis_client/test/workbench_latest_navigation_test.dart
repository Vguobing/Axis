// Synthetic transcript navigation tests. No host, device or persisted data.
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

const _qaDir = String.fromEnvironment('AXIS_LATEST_QA_DIR');
Finder get _latest => find.byKey(const ValueKey('axis-jump-to-latest'));
Finder get _composer => find.byKey(const ValueKey('composer'));

class _LayoutStore implements WorkspaceLayoutStore {
  @override
  Future<WorkspaceLayout?> load() async => WorkspaceLayout();
  @override
  Future<void> save(WorkspaceLayout layout) async {}
}

class _Fixture {
  _Fixture({
    this.english = true,
    this.dark = false,
    this.paginated = false,
    this.first = 1,
    this.last = 80,
    this.count = 80,
    this.size = const Size(1050, 760),
  });
  final bool english, dark, paginated;
  final Size size;
  int first, last, count;
  String selected = 's1';
  Object scope = Object();
  int requests = 0, selectedCalls = 0, sends = 0;
  final revision = ValueNotifier<int>(0);
  final capture = GlobalKey();
  Finder get scroll => find.byKey(PageStorageKey('axis-chat-scroll-$selected'));
  ScrollController controller(WidgetTester tester) => paginated
      ? tester.widget<CustomScrollView>(scroll).controller!
      : tester.widget<ListView>(scroll).controller!;
  Finder row(int seq) =>
      find.byKey(ValueKey('axis-message-msg-$selected-$seq'));

  Json message(int seq, String session) => {
    'seq': seq,
    'id': 'msg-$session-$seq',
    'sessionId': session,
    'role': seq.isEven ? 'assistant' : 'user',
    'body': english
        ? 'Synthetic message $seq. Review the next design change.'
        : '合成演练消息 $seq。检查下一步设计调整。',
    'createdAt': 1700000000000 + seq * 1000,
    'actionId': null,
  };
  void update() => revision.value++;

  Future<AxisHistoryPage> loadOlder(
    String session,
    int before,
    int limit,
  ) async {
    requests++;
    final records = [
      for (int i = (before - limit).clamp(1, before - 1); i < before; i++)
        message(i, session),
    ];
    return AxisHistoryPage.parse(
      {
        'sessionId': session,
        'messages': records,
        'hasMore': false,
        'nextBeforeSeq': null,
      },
      session,
      before,
      limit,
    );
  }

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(revision.dispose);
    var theme = AxisTheme.create(dark ? Brightness.dark : Brightness.light);
    if (_qaDir.isNotEmpty) {
      await tester.runAsync(() async {
        final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
        if (await font.exists()) {
          await (FontLoader(
            'AxisLatestQA',
          )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
          theme = theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: 'AxisLatestQA'),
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
    final store = _LayoutStore();
    await tester.pumpWidget(
      RepaintBoundary(
        key: capture,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          home: Scaffold(
            body: ValueListenableBuilder<int>(
              valueListenable: revision,
              builder: (_, sequence, _) => AxisWorkbench(
                data: {
                  'projects': [
                    {'id': 'p1', 'name': english ? 'Product practice' : '产品练习'},
                  ],
                  'sessions': [
                    for (final id in ['s1', 's2'])
                      {
                        'id': id,
                        'projectId': 'p1',
                        'title': english ? 'Design review $id' : '设计审查 $id',
                        'messageCount': id == selected ? count : 0,
                        'pendingCount': 0,
                      },
                  ],
                  'selectedSessionId': selected,
                  'messages': [
                    for (int i = first; i <= last; i++) message(i, selected),
                  ],
                  'actions': [],
                },
                historyScope: scope,
                onLoadOlder: paginated ? loadOlder : null,
                english: english,
                fresh: true,
                busy: false,
                admin: true,
                deviceName: 'Synthetic QA',
                host: 'Local fixture',
                sequence: sequence,
                notice: '',
                layoutStore: store,
                onSelect: (_) => selectedCalls++,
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
                onRefresh: () {},
                onDeveloper: () {},
                approvalTile: (_) => const SizedBox(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> moveToEnd(WidgetTester tester) async {
    // Test setup: settle the estimate of the lazy message list.
    final position = controller(tester).position;
    for (int i = 0; i < 5; i++) {
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
      if (position.extentAfter <= 1) return;
    }
  }

  Future<void> away(WidgetTester tester) async {
    final position = controller(tester).position;
    position.jumpTo(
      (position.maxScrollExtent - 740).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
    await tester.pumpAndSettle();
    expect(position.extentAfter, greaterThan(112));
    expect(_latest, findsOneWidget);
  }

  Future<void> screenshot(WidgetTester tester, String name) async {
    if (_qaDir.isEmpty) return;
    await tester.runAsync(() async {
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      try {
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(_qaDir).create(recursive: true);
        await File('$_qaDir/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }
}

void main() {
  testWidgets(
    'reading history stays put on append; return latest preserves draft and focus',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester);
      await f.moveToEnd(tester);
      expect(_latest, findsNothing);
      await tester.enterText(_composer, 'Unsent draft');
      await tester.pumpAndSettle();
      final composerRect = tester.getRect(_composer);
      await f.away(tester);
      expect(tester.getRect(_composer), composerRect);
      final position = f.controller(tester).position;
      final readingOffset = position.pixels;
      f.last++;
      f.count++;
      f.update();
      await tester.pumpAndSettle();
      expect(position.pixels, closeTo(readingOffset, 1));
      expect(_latest, findsOneWidget);
      expect(find.text('Jump to latest'), findsOneWidget);
      final semantics = tester.ensureSemantics();
      expect(
        find.bySemanticsLabel(RegExp('Jump to latest message')),
        findsWidgets,
      );
      semantics.dispose();
      await f.screenshot(tester, 'latest-desktop-english-light');
      await tester.tap(_latest);
      await tester.pumpAndSettle();
      expect(position.extentAfter, lessThanOrEqualTo(1));
      expect(_latest, findsNothing);
      expect(f.row(f.last).hitTestable(), findsOneWidget);
      final input = tester.widget<TextField>(_composer);
      expect(input.controller!.text, 'Unsent draft');
      expect(input.focusNode!.hasFocus, isTrue);
      expect(tester.getRect(_composer), composerRect);
      expect(f.requests, 0);
      expect(f.sends, 0);
      expect(f.selectedCalls, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'directed paginated slivers return from older page without forgetting it',
    (tester) async {
      final f = _Fixture(
        paginated: true,
        first: 51,
        last: 100,
        count: 100,
        english: false,
        dark: true,
        size: const Size(1250, 850),
      );
      await f.mount(tester);
      await f.moveToEnd(tester);
      final load = find.byKey(const ValueKey('load-older-history'));
      await tester.tap(load);
      await tester.pumpAndSettle();
      expect(f.requests, 1);
      expect(find.textContaining('100 / 100 条消息'), findsOneWidget);
      final position = f.controller(tester).position;
      expect(position.minScrollExtent, lessThan(0));
      position.jumpTo(position.minScrollExtent + 40);
      await tester.pumpAndSettle();
      expect(_latest, findsOneWidget);
      expect(find.text('回到最新'), findsOneWidget);
      await f.screenshot(tester, 'latest-desktop-chinese-dark');
      await tester.tap(_latest);
      await tester.pumpAndSettle();
      expect(position.extentAfter, lessThanOrEqualTo(1));
      expect(_latest, findsNothing);
      expect(f.row(100), findsOneWidget);
      expect(
        tester.getRect(f.scroll).overlaps(tester.getRect(f.row(100))),
        isTrue,
      );
      expect(find.textContaining('100 / 100 条消息'), findsOneWidget);
      expect(f.requests, 1);
      expect(
        position.minScrollExtent,
        lessThan(0),
        reason: 'older page remains in cache',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'reader gesture wins over pending jump and a new short session has no overlay',
    (tester) async {
      final f = _Fixture();
      await f.mount(tester);
      await f.away(tester);
      await tester.tap(_latest);
      // Immediately take control again, before any deferred jump steps.
      await tester.drag(f.scroll, const Offset(0, 550));
      await tester.pumpAndSettle();
      final position = f.controller(tester).position;
      expect(position.extentAfter, greaterThan(112));
      expect(_latest, findsOneWidget);
      f.selected = 's2';
      f.scope = Object();
      f.first = f.last = f.count = 1;
      f.update();
      await tester.pumpAndSettle();
      expect(_latest, findsNothing);
      expect(f.row(1).hitTestable(), findsOneWidget);
      expect(f.requests + f.selectedCalls + f.sends, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow handheld overlay stays within scroll area, not the composer',
    (tester) async {
      final f = _Fixture(english: false, size: const Size(390, 844));
      await f.mount(tester);
      await f.away(tester);
      final composerRect = tester.getRect(_composer);
      final buttonRect = tester.getRect(_latest);
      expect(buttonRect.bottom, lessThanOrEqualTo(composerRect.top));
      expect(tester.getRect(f.scroll).contains(buttonRect.center), isTrue);
      await f.screenshot(tester, 'latest-mobile-chinese-light');
      // A very small remaining reading area must not render a button over
      // the editor. The keyboard inset is synthetic, no actual device opened.
      tester.view.viewInsets = const FakeViewPadding(bottom: 620);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (_latest.evaluate().isNotEmpty) {
        expect(
          tester.getRect(_latest).bottom,
          lessThanOrEqualTo(tester.getRect(_composer).top),
        );
      }
      expect(f.requests + f.sends + f.selectedCalls, 0);
    },
  );
}
