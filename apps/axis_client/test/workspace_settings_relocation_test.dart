import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/approval_presentation.dart';
import 'package:axis_client/axis_api.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/main.dart';
import 'package:axis_client/preferences.dart';
import 'package:axis_client/remote_devices_dialog.dart';
import 'package:axis_client/workspace_settings.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'workbench_test.dart' show WorkbenchFake;
import 'workbench_ux_test.dart' show fixture;

const qaDir = String.fromEnvironment('AXIS_RELOCATED_SETTINGS_QA_DIR');
final gear = find.byKey(const ValueKey('axis-workspace-bottom-settings'));
final projectPane = find.byKey(const ValueKey('axis-projects-pane'));
final approvalPane = find.byKey(const ValueKey('axis-approvals-pane'));
final composer = find.byKey(const ValueKey('composer'));
Finder section(String name) =>
    find.byKey(ValueKey('axis-settings-section-$name'));

WorkspaceSettingsSnapshot snapshot(Object scope, {bool allowed = true}) => (
  scope: scope,
  layoutAvailable: true,
  sidebarsAvailable: true,
  projectsVisible: true,
  approvalsVisible: true,
  focusActive: false,
  layoutStorageFailed: false,
  devicesVisible: true,
  devicesEnabled: allowed,
  developerVisible: true,
  developerEnabled: allowed,
);

class _RemoteFixture extends WorkbenchFake {
  _RemoteFixture() : super('http://127.0.0.1:8788');
  int reads = 0;
  @override
  bool get remoteAvailable => true;
  @override
  Future<Json> remoteStatus() async {
    reads++;
    return {'state': 'closed', 'reason': 'not_started'};
  }

  @override
  Future<List<Json>> remoteInterfaces() async => [
    {'interfaceName': 'en0', 'address': '192.168.20.9'},
  ];
  @override
  Future<List<Json>> remoteDevices() async => [];
}

Future<void> layoutChord(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('one-shot destination tickets reject changed scope, lock, and workbench replacement', () {
    final c = WorkspaceSettingsController(), owner = Object();
    addTearDown(c.dispose);
    var state = snapshot('scope-A');
    final launches = <WorkspaceSettingsDestination>[];
    c.attach(owner, () => state, (_) {}, launches.add);
    final stale = c.prepare(WorkspaceSettingsDestination.devices)!;
    state = snapshot('scope-B');
    expect(c.launch(stale), false);
    final blocked = c.prepare(WorkspaceSettingsDestination.developer)!;
    state = snapshot('scope-B', allowed: false);
    expect(c.launch(blocked), false);
    expect(c.prepare(WorkspaceSettingsDestination.developer), isNull);
    state = snapshot('scope-B');
    final replaced = c.prepare(WorkspaceSettingsDestination.devices)!;
    c.attach(Object(), () => state, (_) {}, launches.add);
    expect(c.launch(replaced), false);
    final valid = c.prepare(WorkspaceSettingsDestination.devices)!;
    expect(c.launch(valid), true);
    expect(c.launch(valid), false);
    expect(launches, [WorkspaceSettingsDestination.devices]);
  });
  test('approval presentation only normalizes exact titles and preserves arbitrary input', () {
    expect(approvalTitleForDisplay({'title': '保存演练标记'}, false), '保存本地标记');
    expect(
      approvalTitleForDisplay({'title': '保存演练标记-自定义'}, false),
      '保存演练标记-自定义',
    );
    expect(
      approvalTitleForDisplay({'title': 'Demo marker B'}, true),
      'Local marker B',
    );
    expect(
      approvalDescriptionForDisplay({'description': 'custom demo text'}, false),
      'custom demo text',
    );
  });
  testWidgets(
    'open settings observes current authorization availability without leaving the modal',
    (tester) async {
      final controls = WorkspaceSettingsController(), owner = Object();
      addTearDown(controls.dispose);
      var current = snapshot('original');
      final launches = <WorkspaceSettingsDestination>[];
      controls.attach(owner, () => current, (_) {}, launches.add);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                child: const Text('Open'),
                onPressed: () async {
                  final ticket = await showDialog<WorkspaceSettingsLaunch>(
                    context: context,
                    builder: (_) => AxisPreferences(
                      english: false,
                      mode: ThemeMode.dark,
                      onLanguage: (_) {},
                      onTheme: (_) {},
                      isMac: true,
                      workspaceSettings: controls,
                    ),
                  );
                  if (ticket != null) controls.launch(ticket);
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(section('connection'));
      await tester.pumpAndSettle();
      final devices = find.byKey(const ValueKey('axis-settings-phone-devices'));
      final developer = find.byKey(const ValueKey('axis-settings-developer'));
      expect(tester.widget<ListTile>(devices).enabled, isTrue);
      current = snapshot('original', allowed: false);
      controls.refresh(owner);
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(devices).enabled, isFalse);
      expect(tester.widget<ListTile>(developer).enabled, isFalse);
      await tester.tap(devices);
      await tester.pumpAndSettle();
      expect(launches, isEmpty);
      expect(find.byKey(const ValueKey('axis-preferences')), findsOneWidget);
      current = snapshot('replacement');
      controls.refresh(owner);
      await tester.pumpAndSettle();
      expect(tester.widget<ListTile>(devices).enabled, isTrue);
      await tester.tap(devices);
      await tester.pumpAndSettle();
      expect(launches, [WorkspaceSettingsDestination.devices]);
      expect(find.byKey(const ValueKey('axis-preferences')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'layout chords do not steal text, IME, modal focus or phone layout',
    (tester) async {
      await fixture(tester, const Size(1250, 850), integratedMacChrome: true);
      expect(projectPane, findsOneWidget);
      expect(approvalPane, findsOneWidget);
      await tester.tap(composer);
      final field = tester.widget<TextField>(composer);
      field.controller!.value = const TextEditingValue(
        text: '输入中',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 0, end: 3),
      );
      await layoutChord(tester, LogicalKeyboardKey.digit1);
      expect(projectPane, findsOneWidget);
      field.controller!.value = const TextEditingValue(
        text: '草稿',
        selection: TextSelection.collapsed(offset: 2),
      );
      await layoutChord(tester, LogicalKeyboardKey.digit3);
      expect(projectPane, findsOneWidget);
      expect(approvalPane, findsOneWidget);
      field.focusNode!.unfocus();
      Focus.of(
        tester.element(find.byKey(const ValueKey('axis-workspace-toolbar'))),
      ).requestFocus();
      await tester.pumpAndSettle();
      await layoutChord(tester, LogicalKeyboardKey.digit1);
      expect(projectPane, findsNothing);
      await layoutChord(tester, LogicalKeyboardKey.digit1);
      expect(projectPane, findsOneWidget);
      await tester.tap(gear);
      await tester.pumpAndSettle();
      await layoutChord(tester, LogicalKeyboardKey.digit3);
      expect(projectPane, findsOneWidget);
      await tester.tap(section('layout'));
      await tester.pumpAndSettle();
      expect(find.text('工作区布局'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-layout-focus')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '完成'));
      await tester.pumpAndSettle();
      expect(projectPane, findsNothing);
      expect(approvalPane, findsNothing);
      expect(tester.widget<TextField>(composer).controller!.text, '草稿');
      await fixture(
        tester,
        const Size(390, 844),
        showDeveloperTools: false,
        admin: false,
      );
      await tester.tap(
        find.byKey(const ValueKey('axis-workspace-mobile-settings')),
      );
      await tester.pumpAndSettle();
      expect(section('layout'), findsNothing);
      expect(section('connection'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  for (final (size, english, dark) in [
    (const Size(1250, 850), false, true),
    (const Size(720, 760), true, false),
    (const Size(390, 760), false, true),
  ]) {
    testWidgets('actual local settings paths ${size.width}, english=$english', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fake = _RemoteFixture(), root = GlobalKey();
      fake.msgs[0] = {
        'id': 'fixed',
        'role': 'assistant',
        'body': '你好！这是本地演练助手。你输入文字后，主机将保存消息并返回固定的演练回执。没有接入任何真实模型，也不会运行命令。',
      };
      var theme = AxisTheme.create(dark ? Brightness.dark : Brightness.light);
      if (qaDir.isNotEmpty) {
        await tester.runAsync(() async {
          final f = File('/System/Library/Fonts/STHeiti Medium.ttc');
          if (await f.exists()) {
            await (FontLoader(
              'AxisSettingsRouteQA',
            )..addFont(f.readAsBytes().then(ByteData.sublistView))).load();
            theme = theme.copyWith(
              textTheme: theme.textTheme.apply(
                fontFamily: 'AxisSettingsRouteQA',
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
      await tester.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme,
            home: AxisHome(
              english: english,
              integratedMacChrome: true,
              onLanguage: (_) {},
              mode: dark ? ThemeMode.dark : ThemeMode.light,
              onTheme: (_) {},
              apiFactory: (_) => fake,
              useNativeCredential: false,
              initialAddress: 'http://127.0.0.1:8788',
              requireManagedHostProof: false,
              autoLaunchLocalHost: false,
            ),
          ),
        ),
      );
      await tester.enterText(find.byType(TextField).at(1), 'synthetic-token');
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, english ? 'Connect' : '连接'),
      );
      await tester.tap(
        find.widgetWithText(FilledButton, english ? 'Connect' : '连接'),
      );
      await tester.pumpAndSettle();
      expect(fake.reads, 0);
      expect(
        find.byKey(const ValueKey('axis-workspace-more-menu')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('axis-workspace-layout-menu')),
        findsNothing,
      );
      expect(find.textContaining(RegExp('演练|演示|\\b[Dd]emo\\b')), findsNothing);
      Future<void> shot(String page) async {
        expect(tester.takeException(), isNull);
        if (qaDir.isEmpty) return;
        await tester.runAsync(() async {
          final img =
              await (root.currentContext!.findRenderObject()
                      as RenderRepaintBoundary)
                  .toImage();
          try {
            final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
            await Directory(qaDir).create(recursive: true);
            await File(
              '$qaDir/${size.width.toInt()}-${english ? 'en' : 'zh'}-$page.png',
            ).writeAsBytes(bytes!.buffer.asUint8List());
          } finally {
            img.dispose();
          }
        });
      }

      await shot('workspace');
      await tester.tap(gear);
      await tester.pumpAndSettle();
      await shot('appearance');
      for (final page in ['layout', 'keyboard', 'connection', 'guide']) {
        await tester.ensureVisible(section(page));
        await tester.tap(section(page));
        await tester.pumpAndSettle();
        await shot(page);
        expect(fake.reads, 0);
      }
      await tester.ensureVisible(section('connection'));
      await tester.tap(section('connection'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-phone-devices')),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AxisRemoteDevicesDialog), findsOneWidget);
      expect(fake.reads, 1);
      await tester.tap(find.byKey(const ValueKey('remote-done')));
      await tester.pumpAndSettle();
      expect(find.byType(AxisRemoteDevicesDialog), findsNothing);
      await tester.tap(gear);
      await tester.pumpAndSettle();
      await tester.ensureVisible(section('connection'));
      await tester.tap(section('connection'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('axis-settings-developer')));
      await tester.pumpAndSettle();
      expect(
        find.text(english ? 'Back to workbench' : '返回工作台'),
        findsOneWidget,
      );
      expect(fake.reads, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }, skip: !Platform.isMacOS);
  }
}
