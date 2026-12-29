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
    required ValueChanged<ThemeMode> onTheme,
    required ValueChanged<bool> onLanguage,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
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
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-keyboard')),
      );
      await tester.pumpAndSettle();
      expect(find.text('键盘快捷键'), findsOneWidget);
      expect(find.text('⌘Q'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-guide')),
      );
      await tester.pumpAndSettle();
      expect(find.text('关于天枢'), findsOneWidget);
      expect(find.text('调整布局'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-appearance')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('axis-settings-language')));
      await tester.pumpAndSettle();
      expect(languages, [true]);
      expect(find.text('Settings'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Done'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('axis-preferences')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('narrow settings stack sections and retains accessible Done', (
    tester,
  ) async {
    await open(
      tester,
      const Size(390, 620),
      mac: false,
      onTheme: (_) {},
      onLanguage: (_) {},
    );
    final scroll = find.byKey(const ValueKey('axis-settings-mobile-scroll'));
    expect(scroll, findsOneWidget);
    expect(
      find.byKey(const ValueKey('axis-settings-section-keyboard')),
      findsNothing,
    );
    await tester.dragUntilVisible(
      find.text('键盘快捷键'),
      scroll,
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    expect(find.text('键盘快捷键'), findsOneWidget);
    await tester.dragUntilVisible(
      find.text('关于天枢'),
      scroll,
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    expect(find.text('关于天枢'), findsOneWidget);
    expect(
      find.widgetWithText(FilledButton, '完成').hitTestable(),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(FilledButton, '完成'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
