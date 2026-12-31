import 'dart:async';

import 'package:axis_client/preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('appearance map validates exact version, theme and language', () {
    const valid = {'version': 1, 'theme': 'light', 'english': true};
    expect(
      AxisAppearance.fromMap(valid),
      const AxisAppearance(themeMode: ThemeMode.light, english: true),
    );
    expect(AxisAppearance.fromMap(valid)?.toMap(), valid);
    for (final raw in [
      {'version': 2, 'theme': 'dark', 'english': false},
      {'version': true, 'theme': 'dark', 'english': false},
      {'version': 1, 'theme': 'auto', 'english': false},
      {'version': 1, 'theme': 'dark', 'english': 1},
      {'version': 1, 'theme': 'dark', 'english': false, 'synthetic': 'extra'},
      {'version': 1, 'theme': 'light'},
      null,
    ]) {
      expect(AxisAppearance.fromMap(raw), isNull);
    }
  });

  test(
    'native channel accepts only appearance metadata and defaults on errors',
    () async {
      const channel = MethodChannel('axis/appearance');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Map<Object?, Object?>? captured;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'load') {
          return {'version': 1, 'theme': 'system', 'english': true};
        }
        if (call.method == 'save') {
          captured = call.arguments as Map;
          return true;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      const store = NativeAppearanceStore();
      expect(
        await store.load(),
        const AxisAppearance(themeMode: ThemeMode.system, english: true),
      );
      expect(await store.save(const AxisAppearance()), isTrue);
      expect(captured, {'version': 1, 'theme': 'dark', 'english': false});
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'unavailable');
      });
      expect(await store.load(), isNull);
      expect(await store.save(const AxisAppearance()), isFalse);
    },
  );

  Future<void> open(
    WidgetTester tester,
    Size size, {
    required bool mac,
    bool storageFailed = false,
    double textScale = 1,
    required ValueChanged<ThemeMode> onTheme,
    required ValueChanged<bool> onLanguage,
    Future<Object?> Function(MethodCall)? buildInfoMock,
  }) async {
    const channel = MethodChannel('axis/build-info');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      buildInfoMock ??
          (call) async => switch (call.method) {
            'get' => {
              'version': '0.0.128',
              'build': '128',
              'channel': 'local-development',
            },
            'checkUpdate' => {'state': 'unconfigured'},
            _ => null,
          },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => AxisPreferences(
                    english: false,
                    mode: ThemeMode.dark,
                    onTheme: onTheme,
                    onLanguage: onLanguage,
                    isMac: mac,
                    storageFailed: storageFailed,
                  ),
                ),
                child: const Text('Open test settings'),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open test settings'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'desktop settings has grouped sections and functional appearance controls',
    (tester) async {
      ThemeMode? requested;
      final languages = <bool>[];
      await open(
        tester,
        const Size(1250, 900),
        mac: true,
        storageFailed: true,
        onTheme: (mode) => requested = mode,
        onLanguage: languages.add,
      );
      expect(find.byKey(const ValueKey('axis-preferences')), findsOneWidget);
      expect(find.text('设置'), findsOneWidget);
      final dialog = find.byKey(const ValueKey('axis-settings-panel'));
      final originalRect = tester.getRect(dialog);
      expect(find.text('偏好未保存；本次更改仍然有效。'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('axis-settings-section-keyboard')),
        findsOneWidget,
      );
      await tester.tap(find.text('深色'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('浅色').last);
      await tester.pumpAndSettle();
      expect(requested, ThemeMode.light);
      expect(find.text('浅色'), findsOneWidget);
      final generalNav = find.byKey(
        const ValueKey('axis-settings-section-appearance'),
      );
      final shortcutsNav = find.byKey(
        const ValueKey('axis-settings-section-keyboard'),
      );
      tester.widget<TextButton>(generalNav).focusNode!.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextButton>(shortcutsNav).focusNode!.hasFocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('复制 / 粘贴 / 剪切'), findsOneWidget);
      expect(find.text('Cmd+Q'), findsOneWidget);
      expect(tester.getRect(dialog), originalRect);
      expect(find.text('Cmd+Enter'), findsOneWidget);
      expect(find.text('Shift+Enter'), findsOneWidget);
      expect(find.text('在输入框换行'), findsOneWidget);
      expect(find.text('连续按两次退出（主机继续运行）'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-guide')),
      );
      await tester.pumpAndSettle();
      expect(find.text('关于天枢'), findsNothing);
      expect(find.text('调整布局').hitTestable(), findsOneWidget);
      expect(find.text('连接与恢复'), findsOneWidget);
      expect(tester.getRect(dialog), originalRect);
      final helpAbout = find.byKey(const ValueKey('axis-settings-help-about'));
      await tester.ensureVisible(helpAbout);
      await tester.tap(helpAbout);
      await tester.pumpAndSettle();
      expect(find.text('关于天枢').hitTestable(), findsOneWidget);
      expect(
        find.widgetWithText(OutlinedButton, '检查更新').hitTestable(),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-appearance')),
      );
      await tester.pumpAndSettle();
      expect(find.text('外观与语言').hitTestable(), findsOneWidget);
      final language = find.byKey(const ValueKey('axis-settings-language'));
      expect(tester.widget<DropdownButton<bool>>(language).value, false);
      // The real DropdownButton accepts keyboard activation and has a
      // visible Chinese/English choice, not an unexplained English toggle.
      tester.widget<DropdownButton<bool>>(language).focusNode!.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('English'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(languages, [true]);
      expect(find.text('Settings'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('axis-preferences')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow settings expose only the active section and keep Done reachable with keyboard',
    (tester) async {
      await open(
        tester,
        const Size(390, 620),
        mac: false,
        onTheme: (_) {},
        onLanguage: (_) {},
      );
      expect(
        find.byKey(const ValueKey('axis-settings-page-appearance')),
        findsOneWidget,
      );
      expect(find.text('关于天枢'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-keyboard')),
      );
      await tester.pumpAndSettle();
      expect(find.text('当前设备使用屏幕操作。Mac 快捷键在 Mac 上查看。'), findsOneWidget);
      expect(find.text('Cmd+Q'), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-guide')),
      );
      await tester.pumpAndSettle();
      expect(find.text('关于天枢'), findsNothing);
      expect(find.text('调整布局').hitTestable(), findsOneWidget);
      expect(find.text('连接与恢复'), findsOneWidget);
      expect(find.text('连接与开发者工具'), findsNothing);
      expect(find.text('终端'), findsNothing);
      final about = find.byKey(const ValueKey('axis-settings-section-about'));
      await tester.ensureVisible(about);
      await tester.tap(about);
      await tester.pumpAndSettle();
      expect(find.text('关于天枢').hitTestable(), findsOneWidget);
      expect(
        find.widgetWithText(OutlinedButton, '检查更新').hitTestable(),
        findsOneWidget,
      );
      tester.view.viewInsets = const FakeViewPadding(bottom: 350);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(FilledButton, '完成').hitTestable(),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilledButton, '完成'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('version and update deadlines ignore late native replies', (
    tester,
  ) async {
    final metadata = Completer<Object?>();
    final update = Completer<Object?>();
    final calls = <String>[];
    await open(
      tester,
      const Size(1250, 900),
      mac: true,
      onTheme: (_) {},
      onLanguage: (_) {},
      buildInfoMock: (call) {
        calls.add(call.method);
        return switch (call.method) {
          'get' => metadata.future,
          'checkUpdate' => update.future,
          _ => Future<Object?>.value(null),
        };
      },
    );
    await tester.tap(find.byKey(const ValueKey('axis-settings-section-about')));
    await tester.pump();
    expect(calls, ['get']);
    await tester.pump(const Duration(seconds: 2));
    expect(find.textContaining('未知 · 构建 未知'), findsOneWidget);
    metadata.complete({'version': '0.0.128', 'build': '128'});
    await tester.pump();
    expect(find.textContaining('v0.0.0128'), findsNothing);
    expect(find.textContaining('未知 · 构建 未知'), findsOneWidget);

    final check = find.widgetWithText(OutlinedButton, '检查更新');
    await tester.ensureVisible(check);
    await tester.pumpAndSettle();
    await tester.tap(check);
    await tester.pump();
    expect(calls, ['get', 'checkUpdate']);
    expect(find.text('正在检查'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(check).onPressed, isNull);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('无法核实更新渠道。'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(check).onPressed, isNotNull);
    update.complete({'state': 'unconfigured'});
    await tester.pump();
    expect(find.text('无法核实更新渠道。'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '完成'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('closing settings during native requests ignores late results', (
    tester,
  ) async {
    final pending = <Completer<Object?>>[];
    await open(
      tester,
      const Size(390, 620),
      mac: false,
      onTheme: (_) {},
      onLanguage: (_) {},
      buildInfoMock: (call) {
        final result = Completer<Object?>();
        pending.add(result);
        return result.future;
      },
    );
    final about = find.byKey(const ValueKey('axis-settings-section-about'));
    await tester.tap(about);
    await tester.pumpAndSettle();
    final check = find.widgetWithText(OutlinedButton, '检查更新');
    await tester.ensureVisible(check);
    await tester.pumpAndSettle();
    await tester.tap(check);
    await tester.pump();
    expect(pending, hasLength(2));
    expect(find.text('正在检查'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '完成'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('axis-preferences')), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    pending[0].complete({'version': '0.0.128', 'build': '128'});
    pending[1].complete({'state': 'unconfigured'});
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Open test settings'));
    await tester.pumpAndSettle();
    await tester.tap(about);
    await tester.pumpAndSettle();
    expect(pending, hasLength(3));
    expect(find.text('尚未检查'), findsOneWidget);
    expect(find.textContaining('v0.0.0128'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, '完成'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    pending[2].complete(null);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '320px enlarged text, page scroll and window resize keep real controls reachable',
    (tester) async {
      final themes = <ThemeMode>[];
      final languages = <bool>[];
      await open(
        tester,
        const Size(320, 620),
        mac: true,
        textScale: 1.8,
        onTheme: themes.add,
        onLanguage: languages.add,
      );
      final theme = find.byKey(const ValueKey('axis-settings-theme'));
      final language = find.byKey(const ValueKey('axis-settings-language'));
      final guide = find.byKey(const ValueKey('axis-settings-section-guide'));
      final appearance = find.byKey(
        const ValueKey('axis-settings-section-appearance'),
      );
      final keyboard = find.byKey(
        const ValueKey('axis-settings-section-keyboard'),
      );
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(theme);
      await tester.tap(theme);
      await tester.pumpAndSettle();
      await tester.tap(find.text('跟随系统').last);
      await tester.pumpAndSettle();
      expect(themes, [ThemeMode.system]);
      await tester.ensureVisible(language);
      await tester.tap(language);
      await tester.pumpAndSettle();
      await tester.tap(find.text('English').last);
      await tester.pumpAndSettle();
      expect(languages, [true]);
      expect(tester.takeException(), isNull);
      await tester.tap(keyboard);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Cmd+Q'));
      await tester.pumpAndSettle();
      expect(find.text('Cmd+Q').hitTestable(), findsOneWidget);
      await tester.tap(guide);
      await tester.pumpAndSettle();
      expect(find.text('Workspace guide').hitTestable(), findsOneWidget);
      await tester.ensureVisible(find.text('Terminal'));
      await tester.pumpAndSettle();
      expect(find.text('Terminal').hitTestable(), findsOneWidget);
      tester.view.physicalSize = const Size(1200, 820);
      await tester.pumpAndSettle();
      expect(guide.hitTestable(), findsOneWidget);
      await tester.tap(appearance);
      await tester.pumpAndSettle();
      expect(find.text('Appearance & language').hitTestable(), findsOneWidget);
      expect(
        tester.widget<DropdownButton<ThemeMode>>(theme).value,
        ThemeMode.system,
      );
      expect(tester.widget<DropdownButton<bool>>(language).value, true);
      expect(
        find.widgetWithText(FilledButton, 'Done').hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
