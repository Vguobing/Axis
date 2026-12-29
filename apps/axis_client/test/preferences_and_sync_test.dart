import 'dart:async';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'workbench_test.dart' show WorkbenchFake, connect;

class DeferredPollFake extends WorkbenchFake {
  DeferredPollFake(super.address);
  int reads = 0;
  Completer<Json>? delayed;
  Json? stale;
  @override
  Future<Json> stateFor(String? id) async {
    reads++;
    final next = await super.stateFor(id);
    if (reads == 2) {
      stale = next;
      delayed = Completer<Json>();
      return delayed!.future;
    }
    return next;
  }
}

void main() {
  testWidgets('Command comma opens settings and preserves an unsent draft', (
    tester,
  ) async {
    await connect(tester, const Size(1250, 900));
    final composer = find.byKey(const ValueKey('composer'));
    await tester.enterText(composer, '这条草稿不能丢失');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.comma);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('axis-preferences')), findsOneWidget);
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('浅色').last);
    await tester.pumpAndSettle();
    expect(find.text('浅色'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '完成'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('axis-preferences')), findsNothing);
    expect(tester.widget<TextField>(composer).controller!.text, '这条草稿不能丢失');
    expect(Theme.of(tester.element(composer)).brightness, Brightness.light);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'slow background poll does not block a send or overwrite its response',
    (tester) async {
      tester.view.physicalSize = const Size(1250, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fake = DeferredPollFake('http://127.0.0.1:8788');
      await tester.pumpWidget(
        AxisApp(
          requireManagedHostProof: false,
          autoLaunchLocalHost: false,
          apiFactory: (_) => fake,
          useNativeCredential: false,
        ),
      );
      await tester.enterText(find.byType(TextField).at(1), 'fake-token');
      await tester.tap(find.widgetWithText(FilledButton, '连接'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(fake.delayed, isNotNull);
      await tester.enterText(find.byKey(const ValueKey('composer')), '轮询中发送');
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey('send')))
            .onPressed,
        isNotNull,
      );
      await tester.tap(find.byKey(const ValueKey('send')));
      await tester.pumpAndSettle();
      expect(fake.msgs.length, 3);
      expect(find.text('轮询中发送'), findsOneWidget);
      fake.delayed!.complete(fake.stale!);
      await tester.pumpAndSettle();
      expect(find.text('轮询中发送'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'phone explicit send follows the latest message after a long chat and keyboard resize',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fake = WorkbenchFake('http://127.0.0.1:8788');
      for (var i = 0; i < 12; i++) {
        fake.msgs.add({
          'id': 'history$i',
          'role': i.isEven ? 'user' : 'assistant',
          'body': '长会话历史第 $i 条 ' * 8,
        });
      }
      await tester.pumpWidget(
        AxisApp(
          requireManagedHostProof: false,
          autoLaunchLocalHost: false,
          apiFactory: (_) => fake,
          useNativeCredential: false,
        ),
      );
      await tester.enterText(find.byType(TextField).at(1), 'fake-token');
      await tester.ensureVisible(find.widgetWithText(FilledButton, '连接'));
      await tester.tap(find.widgetWithText(FilledButton, '连接'));
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 420);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('composer')),
        '手机刚刚发送的新消息',
      );
      await tester.pump();
      final button = find.byKey(const ValueKey('send'));
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      tester.view.resetViewInsets();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(fake.msgs.where((m) => m['body'] == '手机刚刚发送的新消息').length, 1);
      expect(find.text('手机刚刚发送的新消息').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
