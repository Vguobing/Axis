// Synthetic workbench rendering and exact clipboard behavior only. No host,
// network, native app, user content, URLs, commands or actual model calls.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/message_content.dart';
import 'package:axis_client/mutation_recovery.dart';
import 'package:axis_client/workbench.dart';
import 'package:axis_client/workspace_layout.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const qaDir = String.fromEnvironment('AXIS_MARKUP_QA_DIR');
const codeSource =
    '  final state = "draft";\n  // keep exact spacing   \n  if (a < b) return state;';
const zhRich =
    '''# 下一步工作\n先确认 **目标与风险**，再推进当前任务。\n\n## 检查清单\n- 保留原草稿与上下文\n- 核实状态再进行操作\n2. 查看需要审批的项目\n\n> 不急于执行；先理解现有状态。\n\n```dart\n$codeSource\n```\n\n最后查看 `state` 的原文。''';
const enRich =
    '''# Next steps\nClarify the **goal and risk** before proceeding.\n\n## Checklist\n- Retain the draft and context\n- Verify status before acting\n2. Review pending approvals\n\n> Understand the current state before taking action.\n\n```dart\n$codeSource\n```\n\nReview the original `state` text.''';

class _LayoutStore implements WorkspaceLayoutStore {
  _LayoutStore(this.layout);
  final WorkspaceLayout layout;
  @override
  Future<WorkspaceLayout?> load() async => layout;
  @override
  Future<void> save(WorkspaceLayout layout) async {}
}

class Fixture {
  Fixture({
    required this.records,
    this.size = const Size(1250, 850),
    this.english = false,
    this.dark = true,
    this.integrated = true,
    this.rightOpen = false,
    this.visual = false,
  });
  final List<Json> records;
  final Size size;
  final bool english, dark, integrated, rightOpen, visual;
  final capture = GlobalKey();
  final copied = <String>[], sent = <String>[];
  var otherActions = 0;
  Finder get scroll => find.byKey(const PageStorageKey('axis-chat-scroll-s1'));
  Finder get composer => find.byKey(const ValueKey('composer'));
  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    var theme = AxisTheme.create(dark ? Brightness.dark : Brightness.light);
    if (visual && qaDir.isNotEmpty) {
      await tester.runAsync(() async {
        final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
        if (await font.exists()) {
          await (FontLoader(
            'AxisMarkupQA',
          )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
          theme = theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: 'AxisMarkupQA'),
          );
        }
        final mono = File('/System/Library/Fonts/Menlo.ttc');
        if (await mono.exists()) {
          await (FontLoader(
            'Menlo',
          )..addFont(mono.readAsBytes().then(ByteData.sublistView))).load();
          await (FontLoader(
            'monospace',
          )..addFont(mono.readAsBytes().then(ByteData.sublistView))).load();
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
        key: capture,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          home: Scaffold(
            body: AxisWorkbench(
              data: {
                'projects': [
                  {'id': 'p1', 'name': tr('产品设计工作室', 'Product design studio')},
                ],
                'sessions': [
                  {
                    'id': 's1',
                    'projectId': 'p1',
                    'title': tr('会话阅读与编辑体验', 'Conversation reading & editing'),
                    'messageCount': records.length,
                    'pendingCount': 0,
                  },
                ],
                'selectedSessionId': 's1',
                'messages': records,
                'actions': [],
              },
              english: english,
              fresh: true,
              busy: false,
              admin: true,
              integratedMacChrome: integrated,
              deviceName: 'Synthetic',
              host: 'Local fixture',
              sequence: 3,
              notice: '',
              layoutStore: _LayoutStore(WorkspaceLayout(rightOpen: rightOpen)),
              onSelect: (_) => otherActions++,
              onCreateProject: (_, _) async {
                otherActions++;
                return const MutationOutcome.unknown();
              },
              onCreateSession: (_, _, _) async {
                otherActions++;
                return const MutationOutcome.unknown();
              },
              onSend: (id, body, key) async {
                sent.add(body);
                return const MutationOutcome.unknown();
              },
              onRequestApproval: (_, _) async {
                otherActions++;
                return const MutationOutcome.unknown();
              },
              onRefresh: () => otherActions++,
              onDeveloper: () => otherActions++,
              approvalTile: (_) => const SizedBox(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> top(WidgetTester tester) async {
    final position = tester.widget<ListView>(scroll).controller!.position;
    position.jumpTo(position.minScrollExtent);
    await tester.pumpAndSettle();
  }

  Future<void> bottom(WidgetTester tester) async {
    final position = tester.widget<ListView>(scroll).controller!.position;
    for (var i = 0; i < 4; i++) {
      position.jumpTo(position.maxScrollExtent);
      await tester.pumpAndSettle();
    }
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (qaDir.isEmpty) return;
    await tester.runAsync(() async {
      final image =
          await (capture.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(qaDir).create(recursive: true);
      await File('$qaDir/$name.png').writeAsBytes(png!.buffer.asUint8List());
      image.dispose();
    });
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }
}

Json message(String id, String text, {String role = 'assistant'}) => {
  'id': id,
  'sessionId': 's1',
  'role': role,
  'body': text,
  'createdAt': 1700000000000,
};
void main() {
  testWidgets(
    'render and exact whole source/code copy, no content action from literal links or HTML',
    (tester) async {
      const literal =
          '[unsafe](https://unreachable.invalid) ![image](file:///unreachable)';
      const html = '<script>INVALID_JS()</script>\n# literal heading';
      const system = '# Host action\n```sh\nnot an action\n```';
      final rich = '$zhRich\n\n$literal';
      final f = Fixture(
        records: [
          message('rich', rich),
          message('html', html),
          message('system', system, role: 'system'),
        ],
      );
      await f.mount(tester);
      await f.top(tester);
      expect(find.text('下一步工作'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('下一步工作'),
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.header == true,
          ),
        ),
        findsOneWidget,
      );
      final copyWhole = find.byKey(const ValueKey('axis-copy-message-rich'));
      await tester.tap(copyWhole);
      await tester.pumpAndSettle();
      expect(f.copied, [rich]);
      final copyCode = find.byTooltip('复制代码原文');
      await tester.ensureVisible(copyCode);
      await tester.pumpAndSettle();
      await tester.tap(copyCode);
      await tester.pumpAndSettle();
      expect(f.copied, [rich, codeSource]);
      await tester.ensureVisible(find.text(literal));
      await tester.pumpAndSettle();
      await tester.tap(find.text(literal));
      await tester.pumpAndSettle();
      expect(f.copied, [rich, codeSource]);
      expect(f.otherActions, 0);
      expect(f.sent, isEmpty);
      final content = find.descendant(
        of: find.byKey(const ValueKey('axis-message-rich')),
        matching: find.byType(MessageContent),
      );
      expect(
        find.descendant(of: content, matching: find.byType(Image)),
        findsNothing,
      );
      await f.bottom(tester);
      expect(find.text(html), findsOneWidget);
      expect(find.text(system), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('axis-message-system')),
          matching: find.byTooltip('复制代码原文'),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await f.dispose(tester);
    },
  );
  testWidgets(
    'actual fixed script localization retains explicit original source, arbitrary prefix is not hidden',
    (tester) async {
      const fixed = '你好！这是本地演练助手。你输入文字后，主机将保存消息并返回固定的演练回执。没有接入任何真实模型，也不会运行命令。';
      const arbitrary = '你好！\n# 不得隐藏\n[网址](https://unreachable.invalid)';
      final f = Fixture(
        english: true,
        records: [message('fixed', fixed), message('unknown', arbitrary)],
      );
      await f.mount(tester);
      const rendered = 'Hello. Send a message to try device synchronization.';
      expect(find.text(rendered), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('axis-copy-message-fixed')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('axis-copy-host-source-fixed')),
      );
      await tester.pumpAndSettle();
      expect(f.copied, [rendered, fixed]);
      expect(find.text('不得隐藏'), findsOneWidget);
      expect(find.text('[网址](https://unreachable.invalid)'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('axis-copy-message-unknown')));
      await tester.pumpAndSettle();
      expect(f.copied.last, arbitrary);
      await f.dispose(tester);
    },
  );
  testWidgets(
    'Chinese fixed scripts compact only by exact assistant equality; full copy and safety wording remain',
    (tester) async {
      const greeting =
          '你好！这是本地演练助手。你输入文字后，主机将保存消息并返回固定的演练回执。没有接入任何真实模型，也不会运行命令。';
      const created = '新的演练会话已建立。你可以输入文字体验双端同步；这里不会调用模型或运行命令。';
      const receipt =
          '本地演练回执：已将你的消息保存到主机。此回复由固定程序生成，没有调用 AI。你可以通过「创建演练审批」体验下一步，或切换到另一个设备观察同一会话。';
      const approval = '主机提出一项演练审批：保存无害数据库标记。需要你明确批准或拒绝；不会操作任何真实文件。';
      const appended = '$receipt\n真实用户附加内容不得隐藏';
      final f = Fixture(
        size: const Size(1400, 1100),
        records: [
          message('greeting', greeting),
          message('created', created),
          message('receipt', receipt),
          message('user', greeting, role: 'user'),
          message('appended', appended),
          message('approval', approval, role: 'system'),
        ],
      );
      await f.mount(tester);
      await f.top(tester);
      expect(find.text('你好！发送消息即可体验双端同步。'), findsOneWidget);
      expect(find.text('新会话已建立。'), findsOneWidget);
      expect(find.text('消息已保存到主机。'), findsOneWidget);
      for (final item in [
        ('greeting', greeting),
        ('created', created),
        ('receipt', receipt),
      ]) {
        final original = find.byKey(
          ValueKey('axis-copy-host-source-${item.$1}'),
        );
        await tester.ensureVisible(original);
        await tester.tap(original);
        await tester.pumpAndSettle();
        expect(f.copied.last, item.$2);
      }
      await f.bottom(tester);
      expect(find.text(greeting), findsOneWidget);
      expect(find.text(appended), findsOneWidget);
      expect(
        find.text('主机提出一项审批：保存无害数据库标记。需要你明确批准或拒绝；不会操作任何真实文件。'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('axis-copy-host-source-user')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('axis-copy-host-source-appended')),
        findsNothing,
      );
      final originalApproval = find.byKey(
        const ValueKey('axis-copy-host-source-approval'),
      );
      await tester.ensureVisible(originalApproval);
      await tester.tap(originalApproval);
      await tester.pumpAndSettle();
      expect(f.copied.last, approval);
      expect(tester.takeException(), isNull);
      await f.dispose(tester);
    },
  );
  testWidgets(
    'narrow long code wraps without remote widgets; draft remains and IME shortcut does not send',
    (tester) async {
      final longCode = '${'x' * 180}\n  final result = 1;';
      final raw = '## Long line\n```text\n$longCode\n```';
      final f = Fixture(
        size: const Size(320, 640),
        english: true,
        integrated: false,
        visual: true,
        records: [message('long', raw)],
      );
      await f.mount(tester);
      expect(tester.takeException(), isNull, reason: 'narrow initial layout');
      expect(find.byTooltip('Create approval'), findsOneWidget);
      await f.top(tester);
      await f.shot(tester, '320-dark-en-long-code');
      await tester.tap(f.composer);
      await tester.enterText(f.composer, 'draft line one\ndraft line two');
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(f.composer);
      final controller = field.controller!;
      expect(controller.text, 'draft line one\ndraft line two');
      final code = find.byTooltip('Copy code source');
      await tester.ensureVisible(code);
      await tester.pumpAndSettle();
      await tester.tap(code);
      await tester.pumpAndSettle();
      expect(f.copied, [longCode]);
      await f.shot(tester, '320-dark-en-draft');
      expect(controller.text, 'draft line one\ndraft line two');
      expect(tester.widget<TextField>(f.composer).focusNode!.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
      expect(f.sent, isEmpty);
      await tester.tap(f.composer);
      controller.value = const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      );
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();
      expect(f.sent, isEmpty);
      expect(tester.takeException(), isNull);
      await f.dispose(tester);
    },
  );
  for (final view in [
    (Size(1250, 850), false, true, true, false),
    (Size(1050, 810), true, false, true, true),
    (Size(760, 740), false, false, true, false),
    (Size(390, 844), true, true, false, false),
  ]) {
    testWidgets(
      'visual markup ${view.$1.width} english=${view.$2} dark=${view.$3}',
      (tester) async {
        final f = Fixture(
          size: view.$1,
          english: view.$2,
          dark: view.$3,
          integrated: view.$4,
          rightOpen: view.$5,
          visual: true,
          records: [
            if (view.$1.width >= 1050)
              message(
                'user',
                view.$2 ? 'Please organize the next steps.' : '请整理下一步的工作。',
                role: 'user',
              ),
            message('rich', view.$2 ? enRich : zhRich),
          ],
        );
        await f.mount(tester);
        await f.top(tester);
        final name =
            '${view.$1.width.toInt()}-${view.$3 ? 'dark' : 'light'}-${view.$2 ? 'en' : 'zh'}';
        await f.shot(tester, '$name-top');
        expect(tester.takeException(), isNull);
        await f.bottom(tester);
        await f.shot(tester, '$name-bottom');
        expect(tester.takeException(), isNull);
        await tester.tap(f.composer);
        await tester.enterText(
          f.composer,
          view.$2 ? 'Review the next step before submitting.' : '先确认状态，再进行下一步。',
        );
        await tester.pumpAndSettle();
        expect(f.sent, isEmpty);
        await f.shot(tester, '$name-draft');
        expect(tester.takeException(), isNull);
        await f.dispose(tester);
      },
    );
  }
}
