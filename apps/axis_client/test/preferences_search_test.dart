import 'package:axis_client/preferences.dart';
import 'package:axis_client/workspace_settings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _trigger = ValueKey('axis-settings-search-open');
const _input = ValueKey('axis-settings-search-input');
Finder result(String id) =>
    find.byKey(ValueKey('axis-settings-search-result-$id'));

Future<void> open(
  WidgetTester tester,
  Size size, {
  bool mac = true,
  bool english = false,
  double scale = 1,
  WorkspaceSettingsController? workspace,
  ValueChanged<ThemeMode>? theme,
}) async {
  const buildInfo = MethodChannel('axis/build-info');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    buildInfo,
    (call) async => call.method == 'get'
        ? {'version': '0.0.130', 'build': '130', 'channel': 'local-development'}
        : null,
  );
  addTearDown(() => messenger.setMockMethodCallHandler(buildInfo, null));
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => AxisPreferences(
                english: english,
                mode: ThemeMode.dark,
                onLanguage: (_) {},
                onTheme: theme ?? (_) {},
                isMac: mac,
                workspaceSettings: workspace,
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

Future<void> search(WidgetTester tester, String query) async {
  if (find.byKey(_input).evaluate().isEmpty) {
    await tester.tap(find.byKey(_trigger));
    await tester.pumpAndSettle();
  }
  await tester.enterText(find.byKey(_input), query);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'bilingual search opens exact real theme control without modifying it',
    (tester) async {
      final changes = <ThemeMode>[];
      await open(tester, const Size(1250, 850), theme: changes.add);
      await search(tester, 'dark');
      expect(result('theme'), findsOneWidget);
      expect(result('devices'), findsNothing);
      await tester.tap(result('theme'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('axis-settings-theme')).hitTestable(),
        findsOneWidget,
      );
      expect(changes, isEmpty);
      await tester.tap(find.byKey(const ValueKey('axis-settings-theme')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('浅色').last);
      await tester.pumpAndSettle();
      expect(changes, [ThemeMode.light]);
    },
  );

  testWidgets(
    'no results, Escape and Enter work locally; query is not retained',
    (tester) async {
      await open(tester, const Size(1050, 760), english: true);
      await search(tester, 'not_an_actual_setting');
      expect(find.text('No matching settings'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(_trigger), findsOneWidget);
      expect(find.byKey(const ValueKey('axis-preferences')), findsOneWidget);
      await search(tester, 'cmd+q');
      expect(result('quit'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(
        find.text('Press twice to quit (host continues)').hitTestable(),
        findsOneWidget,
      );
      await tester.tap(find.byKey(_trigger));
      await tester.pumpAndSettle();
      expect(
        find.text('Search themes, shortcuts, connections and more.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('Settings search preserves Chinese IME query on Escape', (
    tester,
  ) async {
    final changes = <ThemeMode>[];
    await open(tester, const Size(1050, 760), theme: changes.add);
    await search(tester, '主题');
    const composing = TextEditingValue(
      text: '主题',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 0, end: 2),
    );
    tester.testTextInput.updateEditingValue(composing);
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byKey(_input));
    expect(field.controller!.value, composing);
    expect(field.focusNode!.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(_input), findsOneWidget);
    expect(field.controller!.value, composing);
    expect(field.focusNode!.hasFocus, isTrue);
    expect(changes, isEmpty);

    tester.testTextInput.updateEditingValue(
      composing.copyWith(composing: TextRange.empty),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(_input), findsNothing);
    expect(find.byKey(_trigger), findsOneWidget);
  });

  testWidgets('Settings search does not submit active Chinese IME query', (
    tester,
  ) async {
    final changes = <ThemeMode>[];
    await open(tester, const Size(1050, 760), theme: changes.add);
    await search(tester, '主题');
    const composing = TextEditingValue(
      text: '主题',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 0, end: 2),
    );
    tester.testTextInput.updateEditingValue(composing);
    await tester.pumpAndSettle();
    final field = tester.widget<TextField>(find.byKey(_input));
    expect(field.controller!.value, composing);
    expect(result('theme'), findsOneWidget);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byKey(_input), findsOneWidget);
    expect(field.controller!.value, composing);
    expect(field.focusNode!.hasFocus, isTrue);
    expect(changes, isEmpty);

    tester.testTextInput.updateEditingValue(
      composing.copyWith(composing: TextRange.empty),
    );
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byKey(_input), findsNothing);
    expect(
      find.byKey(const ValueKey('axis-settings-theme')).hitTestable(),
      findsOneWidget,
    );
    expect(changes, isEmpty);
  });

  testWidgets('Tab can focus a search result and Enter opens it', (
    tester,
  ) async {
    await open(tester, const Size(1050, 760));
    await search(tester, '通用');
    expect(result('theme'), findsOneWidget);
    expect(result('language'), findsOneWidget);
    // Search field -> close -> Done -> first result -> second result.
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
    }
    var secondResultFocused = false;
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((
      element,
    ) {
      if (element.widget.key ==
          const ValueKey('axis-settings-search-result-language')) {
        secondResultFocused = true;
        return false;
      }
      return true;
    });
    expect(secondResultFocused, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byKey(_input), findsNothing);
    expect(
      find.byKey(const ValueKey('axis-settings-language')).hitTestable(),
      findsOneWidget,
    );
  });

  testWidgets(
    'current capabilities determine search results and navigation never executes a mutation',
    (tester) async {
      final workspace = WorkspaceSettingsController();
      final owner = Object();
      var visible = true;
      final layout = <WorkspaceLayoutSetting>[];
      final launches = <WorkspaceSettingsDestination>[];
      workspace.attach(
        owner,
        () => (
          scope: owner,
          layoutAvailable: true,
          sidebarsAvailable: visible,
          projectsVisible: true,
          approvalsVisible: true,
          focusActive: false,
          layoutStorageFailed: false,
          devicesVisible: visible,
          devicesEnabled: false,
          developerVisible: false,
          developerEnabled: false,
        ),
        layout.add,
        launches.add,
      );
      await open(tester, const Size(560, 680), workspace: workspace);
      await search(tester, 'pairing');
      expect(result('devices'), findsOneWidget);
      await tester.tap(result('devices'));
      await tester.pumpAndSettle();
      final device = find.byKey(const ValueKey('axis-settings-phone-devices'));
      expect(device.hitTestable(), findsOneWidget);
      expect(tester.widget<ListTile>(device).enabled, isFalse);
      expect(launches, isEmpty);
      await search(tester, '审批面板');
      expect(result('approvals'), findsOneWidget);
      visible = false;
      workspace.refresh(owner);
      await tester.pumpAndSettle();
      expect(result('approvals'), findsNothing);
      expect(find.text('没有找到相关设置'), findsOneWidget);
      await tester.enterText(find.byKey(_input), '恢复默认布局');
      await tester.pumpAndSettle();
      await tester.tap(result('reset'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('axis-settings-layout-reset')).hitTestable(),
        findsOneWidget,
      );
      expect(layout, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      workspace.dispose();
    },
  );

  testWidgets(
    'narrow enlarged desktop search keeps input, results and destination usable',
    (tester) async {
      await open(tester, const Size(320, 620), scale: 1.4);
      await search(tester, '检查更新');
      expect(result('update').hitTestable(), findsOneWidget);
      await tester.tap(result('update'));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(OutlinedButton, '检查更新').hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mobile layout is unchanged and does not advertise the desktop search',
    (tester) async {
      await open(tester, const Size(390, 844), mac: false);
      expect(find.byKey(_trigger), findsNothing);
    },
  );
}
