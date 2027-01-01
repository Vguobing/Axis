import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:axis_client/outbox.dart';
import 'package:axis_client/outbox_recovery_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final scope = OutboxScope(runtimeId: 'a' * 64, journalId: 'b' * 64);
const content = '原来输入的一条消息';
const originalTarget = 'session-0123456789-very-long-original-target';
OutboxEntry workspace({OutboxKind kind = OutboxKind.message, String? digest}) =>
    OutboxEntry(
      scope: scope,
      kind: kind,
      target: originalTarget,
      digest: digest ?? outboxPayloadDigest(content),
      requestId: 'c' * 48,
      createdAt: 1234,
    );
OutboxEntry decision() => OutboxEntry(
  scope: scope,
  kind: OutboxKind.decision,
  target: 'action-12345-abcdef',
  digest: 'd' * 64,
  requestId: 'e' * 48,
  createdAt: 2345,
  revision: 2,
  choice: 'reject',
);

Widget panel({
  required List<OutboxEntry> entries,
  required OutboxRetry onRetry,
  required Set<String> ids,
  VoidCallback? onRefresh,
  OutboxScope? verifiedScope,
  bool english = false,
}) => MaterialApp(
  home: Scaffold(
    body: OutboxRecoveryPanel(
      entries: entries,
      scope: verifiedScope ?? scope,
      retryableRequestIds: ids,
      english: english,
      busy: false,
      onRefresh: onRefresh ?? () {},
      onRetry: onRetry,
    ),
  ),
);

Finder retryButton(OutboxEntry entry) =>
    find.byKey(ValueKey('outbox-retry-${entry.requestId}'));
final confirmButton = find.byKey(const ValueKey('outbox-confirm-retry'));

const _visualDir = String.fromEnvironment('AXIS_OUTBOX_RECOVERY_QA_DIR');

Future<ThemeData> _visualTheme(
  WidgetTester tester,
  Brightness brightness,
) async {
  var theme = AxisTheme.create(brightness);
  if (_visualDir.isEmpty) return theme;
  await tester.runAsync(() async {
    final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
    if (await font.exists()) {
      await (FontLoader(
        'AxisRecoveryQA',
      )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
      theme = theme.copyWith(
        textTheme: theme.textTheme.apply(fontFamily: 'AxisRecoveryQA'),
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
  return theme;
}

Future<void> _capture(WidgetTester tester, GlobalKey key, String file) async {
  if (_visualDir.isEmpty) return;
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_visualDir).create(recursive: true);
      await File('$_visualDir/$file.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

void main() {
  for (final width in [1250.0, 620.0, 320.0]) {
    testWidgets('compact desktop warning stays reachable at width $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 820);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final english = width != 1250;
      final theme = await _visualTheme(
        tester,
        english ? Brightness.light : Brightness.dark,
      );
      final notice = english
          ? 'Verified durable recovery is unavailable on this host or device. View local records only; use the updated local host.'
          : '此主机或设备未提供已验证的持久恢复能力，当前仅可查看本机记录。请使用新版本机主机。';
      final capture = GlobalKey();
      var refreshed = 0, retried = 0;
      final isBusy = ValueNotifier(false);
      addTearDown(isBusy.dispose);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(width == 320 ? 1.5 : 1)),
            child: child!,
          ),
          home: Scaffold(
            body: Column(
              children: [
                RepaintBoundary(
                  key: capture,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 270),
                    child: ValueListenableBuilder<bool>(
                      valueListenable: isBusy,
                      builder: (_, current, _) => OutboxRecoveryPanel(
                        entries: const [],
                        english: english,
                        notice: notice,
                        compactWhenEmpty: true,
                        busy: current,
                        onRefresh: () => refreshed++,
                        onRetry: (_, _) async => retried++,
                      ),
                    ),
                  ),
                ),
                const Expanded(child: SizedBox()),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final refresh = find.byKey(const ValueKey('outbox-refresh'));
      final explain = find.byTooltip(
        english ? 'Show recovery details' : '查看恢复说明',
      );
      expect(find.text(notice), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(refresh.hitTestable(), findsOneWidget);
      expect(explain.hitTestable(), findsOneWidget);
      await _capture(tester, capture, 'compact-${width.toInt()}');
      await tester.tap(explain);
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          english ? 'never original text or credentials' : '不保存原文或凭据',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await _capture(tester, capture, 'expanded-${width.toInt()}');
      if (width == 320) {
        final scroll = find
            .descendant(
              of: find.byType(OutboxRecoveryPanel),
              matching: find.byType(Scrollable),
            )
            .first;
        final position = tester.state<ScrollableState>(scroll).position;
        expect(position.maxScrollExtent, greaterThan(0));
        await tester.drag(scroll, Offset(0, -position.maxScrollExtent - 120));
        await tester.pumpAndSettle();
        expect(position.pixels, closeTo(position.maxScrollExtent, 2));
        expect(refresh.hitTestable(), findsOneWidget);
        await _capture(tester, capture, 'expanded-scrolled-320');
      }
      isBusy.value = true;
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(refresh).onPressed, isNull);
      expect(find.text(notice), findsOneWidget);
      isBusy.value = false;
      await tester.pumpAndSettle();
      await tester.ensureVisible(refresh);
      await tester.tap(refresh);
      await tester.pumpAndSettle();
      expect(refreshed, 1);
      expect(retried, 0);
      expect(find.text(notice), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('explicit matching original text only; refresh never resends', (
    tester,
  ) async {
    final entry = workspace();
    final retried = <({OutboxEntry entry, String? payload})>[];
    var refreshed = 0;
    await tester.pumpWidget(
      panel(
        entries: [entry],
        ids: {entry.requestId},
        onRefresh: () => refreshed++,
        onRetry: (entry, payload) async =>
            retried.add((entry: entry, payload: payload)),
      ),
    );
    await tester.pumpAndSettle();
    expect(retried, isEmpty);
    expect(find.textContaining(content), findsNothing);
    expect(find.textContaining(entry.target), findsNothing);
    expect(find.textContaining(entry.requestId), findsNothing);
    expect(find.textContaining(entry.digest), findsNothing);
    expect(find.text('待确认原请求'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('outbox-refresh')));
    await tester.pump();
    expect(refreshed, 1);
    expect(retried, isEmpty);
    await tester.ensureVisible(retryButton(entry));
    await tester.tap(retryButton(entry));
    await tester.pumpAndSettle();
    final original = find.byKey(const ValueKey('outbox-original-input'));
    expect(tester.widget<FilledButton>(confirmButton).onPressed, isNull);
    await tester.enterText(original, '不匹配');
    await tester.pumpAndSettle();
    expect(find.text('与原请求摘要不一致'), findsOneWidget);
    expect(tester.widget<FilledButton>(confirmButton).onPressed, isNull);
    expect(retried, isEmpty);
    await tester.enterText(original, '  $content  ');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(confirmButton).onPressed, isNotNull);
    await tester.tap(confirmButton);
    await tester.pumpAndSettle();
    expect(retried, [(entry: entry, payload: content)]);
  });

  testWidgets(
    'decision shows original choice and requires explicit confirmation, sends no text',
    (tester) async {
      final entry = decision();
      final payloads = <String?>[];
      await tester.pumpWidget(
        panel(
          entries: [entry],
          ids: {entry.requestId},
          english: true,
          onRetry: (candidate, payload) async {
            expect(candidate, entry);
            payloads.add(payload);
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('original choice: Reject'), findsOneWidget);
      await tester.tap(retryButton(entry));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('outbox-original-input')), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(payloads, isEmpty);
      await tester.tap(retryButton(entry));
      await tester.pumpAndSettle();
      await tester.tap(confirmButton);
      await tester.pumpAndSettle();
      expect(payloads, [null]);
    },
  );

  testWidgets(
    'unverified scope and inconsistent fixed payload cannot trigger retry',
    (tester) async {
      final entry = workspace(kind: OutboxKind.demoApproval, digest: 'f' * 64);
      final valid = workspace();
      var count = 0;
      await tester.pumpWidget(
        panel(
          entries: [entry],
          ids: {entry.requestId},
          onRetry: (_, _) async => count++,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<OutlinedButton>(retryButton(entry)).onPressed,
        isNull,
      );
      await tester.pumpWidget(
        panel(
          entries: [valid],
          ids: {valid.requestId},
          verifiedScope: OutboxScope(runtimeId: 'a' * 64, journalId: 'f' * 64),
          onRetry: (_, _) async => count++,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<OutlinedButton>(retryButton(valid)).onPressed,
        isNull,
      );
      expect(count, 0);
    },
  );

  testWidgets(
    'fresh state change while confirmation is open disables stale retry',
    (tester) async {
      final entry = workspace();
      var count = 0;
      final ids = ValueNotifier<Set<String>>({entry.requestId});
      addTearDown(ids.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder<Set<String>>(
              valueListenable: ids,
              builder: (_, current, _) => OutboxRecoveryPanel(
                entries: [entry],
                english: false,
                busy: false,
                scope: scope,
                retryableRequestIds: current,
                onRefresh: () {},
                onRetry: (_, _) async => count++,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(retryButton(entry));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('outbox-original-input')),
        content,
      );
      await tester.pumpAndSettle();
      ids.value = {}; // e.g. a refreshed lookup detected conflict.
      await tester.pumpAndSettle();
      await tester.tap(confirmButton);
      await tester.pumpAndSettle();
      expect(count, 0);
      expect(
        tester.widget<OutlinedButton>(retryButton(entry)).onPressed,
        isNull,
      );
    },
  );
}
