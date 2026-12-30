// Explicitly synthetic provider data, never fed to AxisApp production.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/provider_usage_presentation.dart';
import 'package:axis_client/provider_usage_bar.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'provider_usage_presentation_test.dart'
    show clock, balance, window, balanceKey, windowKey;

const qaDir = String.fromEnvironment('AXIS_PROVIDER_USAGE_QA_DIR');

class Fixture {
  Fixture({required this.size, required this.english, required this.dark});
  final Size size;
  final bool english, dark;
  final root = GlobalKey();
  final reads = <UsageEntryKey>[];
  final inspections = <UsageEntryKey>[];
  final data = ValueNotifier<List<ProviderUsageEntry>>([
    ProviderUsageEntry.fixtureRuntime(
      key: (ref: 'local-qwen-fixture', credentialEpoch: null),
      titleZh: '本地 Qwen',
      titleEn: 'Local Qwen',
      state: UsageReadingState.fresh,
      running: true,
      observedAt: clock,
    ),
    balance(),
    window(),
    ProviderUsageEntry.fixtureBalance(
      key: (ref: 'account-unknown-fixture', credentialEpoch: 1),
      titleZh: '未读 API',
      titleEn: 'Unread API',
      state: UsageReadingState.unknown,
      balances: null,
    ),
    ProviderUsageEntry.fixtureBalance(
      key: (ref: 'account-stale-fixture', credentialEpoch: 1),
      titleZh: '过期 API',
      titleEn: 'Stale API',
      state: UsageReadingState.stale,
      balances: [CurrencyBalance(currency: UsageCurrency.usd, total: '7.25')],
      observedAt: clock.subtract(const Duration(minutes: 8)),
    ),
    ProviderUsageEntry.fixtureWindow(
      key: (ref: 'account-zero-fixture', credentialEpoch: 1),
      titleZh: '零额窗口',
      titleEn: 'Zero window',
      state: UsageReadingState.fresh,
      hours: 5,
      remainingPercent: 0,
      observedAt: clock,
      resetAt: clock.add(const Duration(hours: 1)),
    ),
  ]);
  final route = ConversationRoutePresentation.fixtureAccount(window());
  bool active = true;
  ProviderUsageEntry? resolve(UsageEntryKey key) {
    for (final row in data.value) {
      if (row.key == key) return row;
    }
    return null;
  }

  void inspect(BuildContext context, UsageEntryKey key) {
    inspections.add(key);
    unawaited(
      showProviderUsageDetails(
        context,
        key: key,
        resolve: resolve,
        isCurrent: () => active,
        english: english,
        changes: data,
        clock: () => clock,
        onRefreshConfirmed: (requested) async {
          reads.add(requested);
          if (requested == balanceKey) {
            data.value = [
              for (final e in data.value)
                e.key == requested ? balance(amount: '22.40') : e,
            ];
          }
        },
      ),
    );
  }

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var theme = AxisTheme.create(dark ? Brightness.dark : Brightness.light);
    if (qaDir.isNotEmpty) {
      await tester.runAsync(() async {
        final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
        if (await font.exists()) {
          await (FontLoader(
            'AxisUsageQA',
          )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
          theme = theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: 'AxisUsageQA'),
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
    String tr(String zh, String en) => english ? en : zh;
    await tester.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Column(
                children: [
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              tr('模型与用量状态栏', 'Model & usage status bar'),
                              style: theme.textTheme.headlineSmall,
                            ),
                            const SizedBox(height: 10),
                            Text(
                              tr(
                                '合成 UI 演练 · 未接入真实账号或模型',
                                'Synthetic UI sample · no live account or product model',
                              ),
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodySmall,
                            ),
                            const SizedBox(height: 24),
                            Container(
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.surfaceContainerLow,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: theme.colorScheme.outlineVariant,
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    tr(
                                      '当前会话路线（合成演示）',
                                      'Current conversation route (synthetic)',
                                    ),
                                    style: theme.textTheme.bodySmall,
                                  ),
                                  const SizedBox(height: 6),
                                  ConversationRouteBadge(
                                    route: route,
                                    english: english,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  ValueListenableBuilder(
                    valueListenable: data,
                    builder: (_, entries, _) => ProviderUsageBar(
                      entries: entries,
                      english: english,
                      isCurrent: () => active,
                      currentRouteKey: route.accountKey,
                      onInspect: (key) => inspect(ctx, key),
                      changes: data,
                      resolveCurrent: resolve,
                      clock: () => clock,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (qaDir.isEmpty) return;
    await tester.runAsync(() async {
      final image =
          await (root.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(qaDir).create(recursive: true);
      await File('$qaDir/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  Future<void> dispose(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump();
    data.dispose();
  }
}

void main() {
  final overflow = find.byKey(const ValueKey('axis-usage-overflow'));
  final balanceChip = find.byKey(
    const ValueKey('axis-usage-account-balance-fixture-1'),
  );
  final balanceRoster = find.byKey(
    const ValueKey('axis-usage-roster-account-balance-fixture-1'),
  );
  final read = find.byKey(const ValueKey('axis-usage-manual-read')),
      confirm = find.byKey(const ValueKey('axis-confirm-usage-read'));
  testWidgets(
    'narrow overflow preserves meanings; inspecting/refreshing another account leaves the current route bound',
    (tester) async {
      final f = Fixture(size: const Size(720, 670), english: false, dark: true);
      await f.mount(tester);
      expect(overflow, findsOneWidget);
      expect(f.reads, isEmpty);
      expect(f.inspections, isEmpty);
      expect(f.route.accountKey, windowKey);
      await tester.tap(overflow);
      await tester.pumpAndSettle();
      expect(balanceRoster, findsOneWidget);
      expect(find.text('余额 ¥24.80'), findsWidgets);
      await tester.tap(balanceRoster);
      await tester.pumpAndSettle();
      expect(f.inspections, [balanceKey]);
      expect(f.reads, isEmpty);
      expect(find.text('¥24.80'), findsOneWidget);
      await tester.tap(read);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(f.reads, isEmpty);
      await tester.tap(read);
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(f.reads, [balanceKey]);
      expect(find.text('¥22.40'), findsOneWidget);
      expect(f.route.accountKey, windowKey);
      expect(f.inspections, [balanceKey]);
      await f.dispose(tester);
    },
  );
  testWidgets(
    'stale epoch invalidates open details; no confirmation callback after switch',
    (tester) async {
      final f = Fixture(
        size: const Size(1800, 760),
        english: true,
        dark: false,
      );
      await f.mount(tester);
      if (overflow.evaluate().isNotEmpty) {
        await tester.tap(overflow);
        await tester.pumpAndSettle();
        await tester.ensureVisible(balanceRoster);
        await tester.tap(balanceRoster);
      } else {
        expect(balanceChip, findsOneWidget);
        await tester.tap(balanceChip);
      }
      await tester.pumpAndSettle();
      await tester.tap(read);
      await tester.pumpAndSettle();
      f.data.value = [
        for (final e in f.data.value)
          e.key == balanceKey ? balance(epoch: 2) : e,
      ];
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(f.reads, isEmpty);
      expect(find.text('Account scope changed; reopen.'), findsOneWidget);
      expect(f.route.accountKey, windowKey);
      await f.dispose(tester);
    },
  );
  testWidgets(
    'window detail shows reset and zero distinctly; outdated roster key disappears',
    (tester) async {
      final f = Fixture(
        size: const Size(1800, 760),
        english: false,
        dark: true,
      );
      await f.mount(tester);
      final windowChip = find.byKey(
        const ValueKey('axis-usage-account-window-fixture-2'),
      );
      await tester.tap(windowChip);
      await tester.pumpAndSettle();
      expect(find.text('32%'), findsOneWidget);
      expect(find.text('重置时间（本地）'), findsOneWidget);
      await f.shot(tester, '1800-dark-zh-window-detail');
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('axis-usage-account-zero-fixture-1')),
      );
      await tester.pumpAndSettle();
      expect(find.text('0%'), findsOneWidget);
      await f.shot(tester, '1800-dark-zh-zero-detail');
      await f.dispose(tester);
      final narrow = Fixture(
        size: const Size(720, 670),
        english: false,
        dark: true,
      );
      await narrow.mount(tester);
      await tester.tap(overflow);
      await tester.pumpAndSettle();
      expect(balanceRoster, findsOneWidget);
      narrow.data.value = [
        for (final e in narrow.data.value)
          e.key == balanceKey ? balance(epoch: 2) : e,
      ];
      await tester.pumpAndSettle();
      expect(balanceRoster, findsNothing);
      expect(narrow.reads, isEmpty);
      await narrow.dispose(tester);
    },
  );
  for (final view in [
    (Size(1800, 760), false, true),
    (Size(1250, 760), true, false),
    (Size(720, 670), false, true),
    (Size(340, 620), true, false),
  ]) {
    testWidgets(
      'usage visual ${view.$1.width} english=${view.$2} dark=${view.$3}',
      (tester) async {
        final f = Fixture(size: view.$1, english: view.$2, dark: view.$3);
        await f.mount(tester);
        final name =
            '${view.$1.width.toInt()}-${view.$3 ? 'dark' : 'light'}-${view.$2 ? 'en' : 'zh'}';
        await f.shot(tester, '$name-strip');
        expect(tester.takeException(), isNull);
        if (overflow.evaluate().isNotEmpty) {
          await tester.tap(overflow);
          await tester.pumpAndSettle();
          await f.shot(tester, '$name-roster');
          await tester.ensureVisible(balanceRoster);
          await tester.tap(balanceRoster);
        } else {
          await tester.tap(balanceChip);
        }
        await tester.pumpAndSettle();
        await f.shot(tester, '$name-detail');
        expect(f.reads, isEmpty);
        expect(tester.takeException(), isNull);
        await f.dispose(tester);
      },
    );
  }
}
