// Optional offscreen Flutter-engine render, using only QA synthetic data.
// Not a substitute for native Mac window/physical keyboard/phone acceptance.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/main.dart';
import 'package:axis_client/preferences.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/workbench_test.dart' show WorkbenchFake;

class PreviewAppearanceStore implements AppearanceStore {
  AxisAppearance value = const AxisAppearance();
  @override
  Future<AxisAppearance?> load() async => value;
  @override
  Future<bool> save(AxisAppearance selected) async {
    value = selected;
    return true;
  }
}

void main() {
  testWidgets('layout render previews with synthetic content', (tester) async {
    const output = String.fromEnvironment('AXIS_QA_VISUAL_DIR');
    expect(output, isNotEmpty);
    await tester.runAsync(() async {
      // System font is used solely to render legible QA pixels locally, not
      // added as a project asset or distributed as a font file.
      final font = File('/System/Library/Fonts/Hiragino Sans GB.ttc');
      if (await font.exists()) {
        final data = await font.readAsBytes();
        final loader = FontLoader('Roboto')
          ..addFont(Future.value(ByteData.sublistView(data)));
        await loader.load();
      }
      final iconFile = File(
        'build/macos/Build/Products/Debug/Axis.app/Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
      );
      if (await iconFile.exists()) {
        final bytes = await iconFile.readAsBytes();
        final icons = FontLoader('MaterialIcons')
          ..addFont(Future.value(ByteData.sublistView(bytes)));
        await icons.load();
      }
    });
    tester.view.physicalSize = const Size(1250, 788);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fake = WorkbenchFake('http://127.0.0.1:8788');
    fake.msgs.addAll([
      {'id': 'sample-user', 'role': 'user', 'body': '整理这个项目的结构，确认下一步需要处理的事项。'},
      {
        'id': 'sample-answer',
        'role': 'assistant',
        'body':
            '本地演练回执：项目结构已经列入当前工作区。你可以在右侧查看演练审批，或继续发送消息。这个响应来自固定演练程序，没有调用真实模型。',
      },
    ]);
    await fake.requestDemoApproval('session1', 'qa-preview-only');
    fake.cards.add({
      ...fake.cards.first,
      'id': 'sample-completed',
      'status': 'succeeded',
      'effectCount': 1,
    });
    final key = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: AxisApp(
          integratedMacChrome: true,
          apiFactory: (_) => fake,
          appearanceStore: PreviewAppearanceStore(),
          requireManagedHostProof: false,
          autoLaunchLocalHost: false,
          useNativeCredential: false,
        ),
      ),
    );
    Future<void> capture(String name) async {
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 1);
        try {
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory(output).create(recursive: true);
          await File('$output/axis-widget-$name.png')
              .writeAsBytes(png!.buffer.asUint8List(), flush: true);
        } finally {
          image.dispose();
        }
      });
    }

    // Decode the real bundled logo before the initial offscreen frame.
    await tester.runAsync(() async {
      await precacheImage(
        const AssetImage('assets/axis_mark.png'),
        key.currentContext!,
      );
    });
    await tester.pumpAndSettle();
    await capture('login');
    await tester.enterText(
      find.byType(TextField).at(1),
      'synthetic-preview-token',
    );
    await tester.tap(find.widgetWithText(FilledButton, '连接'));
    await tester.pumpAndSettle();
    await capture('default');
    await tester.drag(
      find.byKey(const ValueKey('axis-projects-divider')),
      const Offset(85, 0),
    );
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(const ValueKey('axis-approvals-divider')),
      const Offset(-65, 0),
    );
    await tester.pumpAndSettle();
    await capture('resized');
    await tester.tap(find.byKey(const ValueKey('axis-workspace-layout-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('进入专注模式'));
    await tester.pumpAndSettle();
    await capture('focus');
    await tester.tap(find.byKey(const ValueKey('axis-workspace-layout-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('退出专注模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('设置 (⌘,)'));
    await tester.pumpAndSettle();
    await capture('settings');
    await tester.tap(
      find.byKey(const ValueKey('axis-settings-section-keyboard')),
    );
    await capture('settings-shortcuts');
    await tester.tap(find.byKey(const ValueKey('axis-settings-section-guide')));
    await capture('settings-help');
    await tester.tap(
      find.byKey(const ValueKey('axis-settings-section-appearance')),
    );
    await tester.pumpAndSettle();
    final language = find.byKey(const ValueKey('axis-settings-language'));
    await tester.tap(language);
    await tester.pumpAndSettle();
    await tester.tap(find.text('English').last);
    await capture('settings-english');
    await tester.tap(language);
    await tester.pumpAndSettle();
    await tester.tap(find.text('简体中文').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('浅色').last);
    await tester.pumpAndSettle();
    await capture('settings-light');
    await tester.tap(find.widgetWithText(FilledButton, '完成'));
    await tester.pumpAndSettle();
    await capture('light-workspace');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
