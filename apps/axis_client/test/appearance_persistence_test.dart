import 'dart:async';

import 'package:axis_client/main.dart';
import 'package:axis_client/preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class MemoryAppearanceStore implements AppearanceStore {
  MemoryAppearanceStore({
    this.value,
    this.loadGate,
    this.firstSaveGate,
    this.firstSaveSucceeds = true,
  });
  AxisAppearance? value;
  final Completer<AxisAppearance?>? loadGate;
  final Completer<void>? firstSaveGate;
  final bool firstSaveSucceeds;
  final started = <AxisAppearance>[];
  final saved = <AxisAppearance>[];
  @override
  Future<AxisAppearance?> load() async =>
      loadGate == null ? value : loadGate!.future;
  @override
  Future<bool> save(AxisAppearance value) async {
    started.add(value);
    final first = started.length == 1;
    if (first && firstSaveGate != null) {
      await firstSaveGate!.future;
    }
    if (first && !firstSaveSucceeds) return false;
    saved.add(value);
    this.value = value;
    return true;
  }
}

Future<void> showApp(WidgetTester tester, AppearanceStore store) async {
  tester.view.physicalSize = const Size(1200, 820);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    AxisApp(
      appearanceStore: store,
      autoLaunchLocalHost: false,
      useNativeCredential: false,
      requireManagedHostProof: false,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> closeApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

void main() {
  testWidgets('stored appearance applies without connecting to a host', (
    tester,
  ) async {
    final store = MemoryAppearanceStore(
      value: const AxisAppearance(themeMode: ThemeMode.light, english: true),
    );
    await showApp(tester, store);
    expect(find.text('Connect to Axis'), findsOneWidget);
    expect(
      Theme.of(tester.element(find.text('Connect to Axis'))).brightness,
      Brightness.light,
    );
    expect(store.started, isEmpty);
    await closeApp(tester);
  });
  testWidgets('late read cannot replace a newer user selection', (
    tester,
  ) async {
    final gate = Completer<AxisAppearance?>(),
        store = MemoryAppearanceStore(loadGate: gate);
    await showApp(tester, store);
    await tester.tap(find.text('EN'));
    await tester.pumpAndSettle();
    expect(find.text('Connect to Axis'), findsOneWidget);
    gate.complete(
      const AxisAppearance(themeMode: ThemeMode.light, english: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connect to Axis'), findsOneWidget);
    expect(
      Theme.of(tester.element(find.text('Connect to Axis'))).brightness,
      Brightness.dark,
    );
    expect(store.saved.single.english, true);
    await closeApp(tester);
  });
  testWidgets('rapid choices persist in order rather than stale write wins', (
    tester,
  ) async {
    final gate = Completer<void>(),
        store = MemoryAppearanceStore(firstSaveGate: gate);
    await showApp(tester, store);
    await tester.tap(find.text('EN'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('中文'));
    await tester.pumpAndSettle();
    expect(find.text('连接天枢'), findsOneWidget);
    expect(store.started.length, 1);
    gate.complete();
    await tester.pumpAndSettle();
    expect(store.saved.map((x) => x.english), [true, false]);
    expect(store.value?.english, false);
    await closeApp(tester);
  });
  testWidgets(
    'late startup read updates already open settings and explicit language selection',
    (tester) async {
      final gate = Completer<AxisAppearance?>();
      final store = MemoryAppearanceStore(loadGate: gate);
      await showApp(tester, store);
      await tester.tap(find.byTooltip('设置 (⌘,)'));
      await tester.pumpAndSettle();
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('深色'), findsOneWidget);
      final field = find.byKey(const ValueKey('axis-settings-language'));
      expect(tester.widget<DropdownButton<bool>>(field).value, false);

      // The startup load arrives while the modal is already mounted.
      gate.complete(
        const AxisAppearance(themeMode: ThemeMode.light, english: true),
      );
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsOneWidget);
      expect(find.text('Language · 语言'), findsOneWidget);
      expect(find.text('Light'), findsOneWidget);
      expect(find.text('Dark'), findsNothing);
      expect(tester.widget<DropdownButton<bool>>(field).value, true);
      expect(store.started, isEmpty);

      // Select Chinese explicitly, not toggle from a stale independent
      // modal value. Preserve the just-loaded theme.
      await tester.tap(field);
      await tester.pumpAndSettle();
      await tester.tap(find.text('简体中文').last);
      await tester.pumpAndSettle();
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('浅色'), findsOneWidget);
      expect(tester.widget<DropdownButton<bool>>(field).value, false);
      expect(
        store.saved.single,
        const AxisAppearance(themeMode: ThemeMode.light, english: false),
      );

      await tester.tap(find.text('浅色'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('深色').last);
      await tester.pumpAndSettle();
      expect(find.text('深色'), findsOneWidget);
      expect(store.saved.last, const AxisAppearance());
      await tester.tap(find.widgetWithText(FilledButton, '完成'));
      await tester.pumpAndSettle();
      expect(find.text('连接天枢'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await closeApp(tester);
    },
  );

  testWidgets(
    'settings failure banner tracks async save result without reopening',
    (tester) async {
      final gate = Completer<void>();
      final store = MemoryAppearanceStore(
        firstSaveGate: gate,
        firstSaveSucceeds: false,
      );
      await showApp(tester, store);
      await tester.tap(find.byTooltip('设置 (⌘,)'));
      await tester.pumpAndSettle();
      const warning = '偏好未保存；本次更改仍然有效。';
      expect(find.text(warning), findsNothing);
      await tester.tap(find.text('深色'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('浅色').last);
      await tester.pumpAndSettle();
      expect(find.text('浅色'), findsOneWidget);
      expect(find.text(warning), findsNothing);
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.text(warning), findsOneWidget);

      // A subsequent successful save clears the failure immediately.
      await tester.tap(find.text('浅色'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('深色').last);
      await tester.pumpAndSettle();
      expect(find.text(warning), findsNothing);
      expect(store.saved.single, const AxisAppearance());
      expect(tester.takeException(), isNull);
      await closeApp(tester);
    },
  );
}
