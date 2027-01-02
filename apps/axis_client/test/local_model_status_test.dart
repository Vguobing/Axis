import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/local_model_inventory.dart';
import 'package:axis_client/local_model_status.dart';
import 'package:axis_client/main.dart';
import 'package:axis_client/workbench.dart';
import 'package:axis_client/workspace_layout.dart';
import 'package:axis_client/mutation_recovery.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'local_model_inventory_test.dart' show fixtureReply, fixtureScope;
import 'outbox_integration_test.dart' show DurableFake, MemoryStore;

class _LayoutStore implements WorkspaceLayoutStore {
  @override
  Future<WorkspaceLayout?> load() async => WorkspaceLayout();
  @override
  Future<void> save(WorkspaceLayout layout) async {}
}

const _qa = String.fromEnvironment('AXIS_INVENTORY_QA_DIR');

class Fake extends DurableFake {
  Fake({this.initialFresh = false}) : super(MemoryStore()) {
    // Full fixed production greeting, not the abbreviated arbitrary base fixture.
    msgs[0] = {
      'id': 'first',
      'role': 'assistant',
      'body': '你好！这是本地演练助手。你输入文字后，主机将保存消息并返回固定的演练回执。没有接入任何真实模型，也不会运行命令。',
    };
  }
  bool initialFresh;
  bool advertiseInventory = true;
  final calls = <String>[];
  int cancels = 0;
  Completer<LocalModelInventory>? wait;
  @override
  LocalInventoryScope? get localInventoryScope =>
      advertiseInventory ? fixtureScope() : null;
  @override
  void cancelLocalModelInventory() {
    cancels++;
  }

  @override
  Future<LocalModelInventory> localModelInventoryStatus() async {
    calls.add('status');
    return LocalModelInventory.parse(
      fixtureReply(localInventoryScope!, fresh: initialFresh),
      localInventoryScope!,
    );
  }

  @override
  Future<LocalModelInventory> refreshLocalModelInventory({
    required bool confirmed,
  }) async {
    expect(confirmed, true);
    calls.add('refresh');
    return wait?.future ??
        LocalModelInventory.parse(
          fixtureReply(localInventoryScope!),
          localInventoryScope!,
        );
  }
}

Future<void> shot(WidgetTester tester, GlobalKey key, String name) async {
  if (_qa.isEmpty) return;
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage();
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory(_qa).create(recursive: true);
    await File('$_qa/$name.png').writeAsBytes(png!.buffer.asUint8List());
    image.dispose();
  });
}

void main() {
  final chip = find.byKey(const ValueKey('axis-local-model-usage')),
      refresh = find.byKey(const ValueKey('axis-local-model-refresh')),
      confirm = find.byKey(const ValueKey('axis-confirm-local-model-refresh'));
  testWidgets(
    'actual Mac workbench binds cache once, detail/Cancel never refresh, explicit yes once',
    (tester) async {
      tester.view.physicalSize = const Size(1250, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = Fake();
      await tester.pumpWidget(
        AxisApp(
          integratedMacChrome: true,
          apiFactory: (_) => api,
          outboxStore: api.store,
          autoLaunchLocalHost: false,
          useNativeCredential: false,
        ),
      );
      await tester.enterText(find.byType(TextField).at(1), 'synthetic-token');
      await tester.tap(find.widgetWithText(FilledButton, '连接'));
      await tester.pumpAndSettle();
      expect(api.calls, ['status']);
      expect(chip, findsOneWidget);
      expect(
        find.byKey(const ValueKey('axis-conversation-route-label')),
        findsOneWidget,
      );
      expect(find.text('本机记录'), findsOneWidget);
      expect(find.text('DeepSeek API'), findsNothing);
      expect(find.text('合成示例'), findsNothing);
      final gear = find.byKey(const ValueKey('axis-workspace-bottom-settings'));
      expect(gear.hitTestable(), findsOneWidget);
      expect(tester.getRect(gear).left, lessThan(tester.getRect(chip).left));
      await tester.tap(gear);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('axis-preferences')), findsOneWidget);
      expect(api.calls, ['status']);
      await tester.tap(find.widgetWithText(FilledButton, '完成'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('axis-preferences')), findsNothing);
      expect(api.calls, ['status']);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(api.calls, ['status']);
      await tester.tap(find.byKey(const ValueKey('axis-local-model-settings')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('axis-settings-page-models')),
        findsOneWidget,
      );
      expect(api.calls, ['status']);
      await tester.tap(find.widgetWithText(FilledButton, '完成'));
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();

      await tester.tap(refresh);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(api.calls, ['status']);
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(api.calls, ['status', 'refresh']);
      expect(find.text('alpha:7b'), findsOneWidget);
      expect(find.text('剩余额度：未知'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('axis-local-chat-unavailable')),
        findsOneWidget,
      );
      expect(find.text('模型对话尚未接入'), findsOneWidget);
      expect(find.textContaining('暂不可选'), findsWidgets);
      expect(
        find.ancestor(
          of: find.text('alpha:7b'),
          matching: find.byType(TextButton),
        ),
        findsNothing,
      );
      await tester.pump(const Duration(seconds: 4));
      expect(api.calls, ['status', 'refresh']);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
    skip: !Platform.isMacOS,
  );
  testWidgets(
    'ordinary Mac without inventory proof shows unknown, routes to real model settings only',
    (tester) async {
      tester.view.physicalSize = const Size(1250, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = Fake()..advertiseInventory = false;
      await tester.pumpWidget(
        AxisApp(
          integratedMacChrome: true,
          apiFactory: (_) => api,
          outboxStore: api.store,
          autoLaunchLocalHost: false,
          useNativeCredential: false,
        ),
      );
      await tester.enterText(find.byType(TextField).at(1), 'synthetic-token');
      await tester.tap(find.widgetWithText(FilledButton, '连接'));
      await tester.pumpAndSettle();
      final unknown = find.byKey(const ValueKey('axis-local-model-unknown'));
      expect(unknown.hitTestable(), findsOneWidget);
      expect(find.text('本机模型 · 状态未知'), findsOneWidget);
      expect(chip, findsNothing);
      expect(api.calls, isEmpty);
      await tester.tap(unknown);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('axis-settings-page-models')),
        findsOneWidget,
      );
      expect(find.text('未连接目录'), findsOneWidget);
      expect(find.text('未知'), findsOneWidget);
      expect(find.text('alpha:7b'), findsNothing);
      expect(api.calls, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
    skip: !Platform.isMacOS,
  );

  testWidgets(
    'compact unknown chip has a truthful tooltip and is keyboard reachable without a host',
    (tester) async {
      final controller = LocalModelStatusController();
      var opens = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 120,
                child: LocalModelStatusBar(
                  controller: controller,
                  english: true,
                  onModelPreferences: () => opens++,
                ),
              ),
            ),
          ),
        ),
      );
      expect(
        find.byTooltip(
          'Local model status unknown · Open Models & services settings',
        ),
        findsOneWidget,
      );
      final unknown = find.byKey(const ValueKey('axis-local-model-unknown'));
      expect(unknown.hitTestable(), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      var focused = false;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
        element,
      ) {
        if (element.widget.key == const ValueKey('axis-local-model-unknown')) {
          focused = true;
          return false;
        }
        return true;
      });
      expect(focused, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(opens, 1);
      expect(controller.inventory, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    },
  );

  testWidgets(
    'narrow verified catalogue keeps its identifiable inspection action',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final api = Fake(initialFresh: true);
      final controller = LocalModelStatusController();
      controller.bind(api, api.localInventoryScope!, () => true);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 120,
                child: LocalModelStatusBar(
                  controller: controller,
                  english: true,
                  onModelPreferences: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(api.calls, ['status']);
      expect(chip.hitTestable(), findsOneWidget);
      expect(find.byKey(const ValueKey('axis-usage-overflow')), findsNothing);
      expect(
        find.ancestor(
          of: chip,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Tooltip &&
                (widget.message ?? '').contains('Quota unknown') &&
                (widget.message ?? '').contains('Chat not connected'),
          ),
        ),
        findsOneWidget,
      );
      expect(tester.getSize(chip).width, lessThanOrEqualTo(104));
      final data = tester.getSemantics(chip).getSemanticsData();
      expect('${data.label} ${data.tooltip}', contains('Quota unknown'));
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      var focused = false;
      FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
        element,
      ) {
        if (element.widget.key == const ValueKey('axis-local-model-usage')) {
          focused = true;
          return false;
        }
        return true;
      });
      expect(focused, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('alpha:7b'), findsOneWidget);
      expect(find.text('Remaining quota: unknown'), findsOneWidget);
      expect(api.calls, ['status']);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      await tester.pump();
      semantics.dispose();
    },
  );

  testWidgets(
    'Chinese catalogue at 150 percent text scale retains named icon at 70px and never creates a zero-width action',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final api = Fake(initialFresh: true);
      final controller = LocalModelStatusController();
      final width = ValueNotifier<double>(70);
      controller.bind(api, api.localInventoryScope!, () => true);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(1.5)),
                child: Center(
                  child: ValueListenableBuilder(
                    valueListenable: width,
                    builder: (_, width, _) => SizedBox(
                      width: width,
                      child: LocalModelStatusBar(
                        controller: controller,
                        english: false,
                        onModelPreferences: () {},
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(chip.hitTestable(), findsOneWidget);
      expect(tester.getSize(chip).width, lessThanOrEqualTo(54));
      expect(
        find.descendant(of: chip, matching: find.byType(Icon)),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('axis-usage-overflow')), findsNothing);
      final data = tester.getSemantics(chip).getSemanticsData();
      expect(data.label, contains('本机'));
      expect(data.label, contains('额度未知'));
      expect(data.label, contains('对话未接入'));
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      final mouse = await tester.createGesture(
        kind: ui.PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: const Offset(2, 2));
      await mouse.moveTo(tester.getCenter(chip));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.textContaining('Ollama 目录 · 对话未接入'), findsOneWidget);
      await mouse.moveTo(const Offset(2, 2));
      await tester.pumpAndSettle();
      await mouse.removePointer();
      for (final narrow in [16.0, 0.0]) {
        width.value = narrow;
        await tester.pumpAndSettle();
        expect(chip, findsNothing);
        expect(find.byKey(const ValueKey('axis-usage-overflow')), findsNothing);
        expect(tester.takeException(), isNull);
      }
      width.value = 180;
      await tester.pumpAndSettle();
      expect(chip.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(api.calls, ['status']);
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
      width.dispose();
      await tester.pump();
      semantics.dispose();
    },
  );

  test(
    'same target/scope rebind never authorizes an old detail token',
    () async {
      final fake = Fake(initialFresh: true),
          controller = LocalModelStatusController();
      controller.bind(fake, fake.localInventoryScope!, () => true);
      await Future<void>.delayed(Duration.zero);
      final old = controller.identity;
      controller.clear();
      controller.bind(fake, fake.localInventoryScope!, () => true);
      await Future<void>.delayed(Duration.zero);
      expect(controller.isCurrent(old), false);
      expect(controller.isCurrent(controller.identity), true);
      await controller.refreshConfirmed(old);
      expect(fake.calls, ['status', 'status']);
      controller.dispose();
    },
  );
  for (final theme in [Brightness.light, Brightness.dark]) {
    testWidgets(
      'render ${theme.name} responsive status detail, scope cancellation',
      (tester) async {
        final english = theme == Brightness.light,
            width = english ? 720.0 : 1250.0;
        tester.view.physicalSize = Size(width, 760);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final api = Fake(initialFresh: true),
            controller = LocalModelStatusController(),
            key = GlobalKey();
        var current = true;
        controller.bind(api, api.localInventoryScope!, () => current);
        await tester.pump();
        var themeData = AxisTheme.create(theme);
        if (_qa.isNotEmpty) {
          await tester.runAsync(() async {
            final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
            if (await font.exists()) {
              await (FontLoader(
                'AxisInventoryQA',
              )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
              themeData = themeData.copyWith(
                textTheme: themeData.textTheme.apply(
                  fontFamily: 'AxisInventoryQA',
                ),
              );
            }
            final icons = File(
              'build/macos/Build/Products/Debug/Axis.app/Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
            );
            if (await icons.exists()) {
              await (FontLoader('MaterialIcons')
                    ..addFont(icons.readAsBytes().then(ByteData.sublistView)))
                  .load();
            }
          });
        }
        final fakeSnapshot = await api.stateFor(null);
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: themeData,
              home: Scaffold(
                body: AxisWorkbench(
                  integratedMacChrome: true,
                  localModelStatus: controller,
                  data: fakeSnapshot['workbench'],
                  english: english,
                  fresh: true,
                  busy: false,
                  admin: true,
                  deviceName: 'Synthetic',
                  host: 'Local fixture',
                  sequence: 1,
                  notice: '',
                  layoutStore: _LayoutStore(),
                  onSelect: (_) {},
                  onCreateProject: (_, _) async =>
                      const MutationOutcome.unknown(),
                  onCreateSession: (_, _, _) async =>
                      const MutationOutcome.unknown(),
                  onSend: (_, _, _) async => const MutationOutcome.unknown(),
                  onRequestApproval: (_, _) async =>
                      const MutationOutcome.unknown(),
                  onRefresh: () {},
                  onDeveloper: () {},
                  onPreferences: () {},
                  onModelPreferences: () {},
                  approvalTile: (_) => const SizedBox(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final gear = find.byKey(
          const ValueKey('axis-workspace-bottom-settings'),
        );
        expect(gear.hitTestable(), findsOneWidget);
        expect(tester.getRect(gear).left, lessThan(tester.getRect(chip).left));
        expect(
          find.ancestor(
            of: chip,
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Tooltip &&
                  (w.message ?? '').contains(
                    english ? 'Chat not connected' : '对话未接入',
                  ),
            ),
          ),
          findsOneWidget,
        );
        await shot(tester, key, 'bar-${theme.name}');
        await tester.tap(chip);
        await tester.pumpAndSettle();
        await shot(tester, key, 'detail-${theme.name}');
        expect(find.text('alpha:7b'), findsOneWidget);
        expect(tester.takeException(), isNull);
        api.wait = Completer();
        await tester.tap(refresh);
        await tester.pumpAndSettle();
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        current = false;
        controller.clear();
        api.wait!.complete(
          LocalModelInventory.parse(
            fixtureReply(api.localInventoryScope!),
            api.localInventoryScope!,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('alpha:7b'), findsNothing);
        expect(api.calls, ['status', 'refresh']);
        expect(api.cancels, isPositive);
        await tester.tap(find.byTooltip(english ? 'Close' : '关闭'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('axis-local-model-unknown')).hitTestable(),
          findsOneWidget,
        );
        expect(chip, findsNothing);
        await shot(tester, key, 'unknown-${theme.name}');
        await tester.pumpWidget(const SizedBox());
        controller.dispose();
        await tester.pump();
      },
    );
  }
}
