import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/local_model_settings_presentation.dart';
import 'package:axis_client/local_model_status.dart';
import 'package:axis_client/preferences.dart';
import 'package:axis_client/workspace_settings.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'local_model_inventory_test.dart' show fixtureScope;
import 'local_model_status_test.dart' as inventory_fixture show Fake;

const qaDir = String.fromEnvironment('AXIS_SETTINGS_QA_DIR');

void main() {
  for (final (size, en, dark, mac) in [
    (const Size(1250, 850), false, true, true),
    (const Size(1050, 760), true, false, true),
    (const Size(760, 690), false, false, true),
    (const Size(560, 680), false, true, true),
    (const Size(390, 844), false, false, false),
    (const Size(320, 620), true, true, false),
  ]) {
    testWidgets('settings visual ${size.width} en=$en dark=$dark', (
      tester,
    ) async {
      const buildInfoChannel = MethodChannel('axis/build-info');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(buildInfoChannel, (call) async {
        return switch (call.method) {
          'get' => {
            'version': '0.0.128',
            'build': '128',
            'channel': 'local-development',
          },
          'checkUpdate' => {'state': 'unconfigured'},
          _ => null,
        };
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(buildInfoChannel, null),
      );
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final inventory = LocalModelStatusController();
      final api = inventory_fixture.Fake(initialFresh: true);
      inventory.bind(api, fixtureScope(), () => true);
      final candidate = ValueNotifier(CandidateModelSettingsState.ready);
      await tester.pump();
      final workspace = WorkspaceSettingsController();
      final owner = Object();
      if (mac) {
        workspace.attach(
          owner,
          () => (
            scope: owner,
            layoutAvailable: true,
            sidebarsAvailable: true,
            projectsVisible: true,
            approvalsVisible: false,
            focusActive: false,
            layoutStorageFailed: false,
            devicesVisible: true,
            devicesEnabled: true,
            developerVisible: true,
            developerEnabled: true,
          ),
          (_) {},
          (_) {},
        );
      }
      final root = GlobalKey();
      var theme = AxisTheme.create(dark ? Brightness.dark : Brightness.light);
      if (qaDir.isNotEmpty) {
        await tester.runAsync(() async {
          final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
          if (await font.exists()) {
            await (FontLoader(
              'AxisSettingsQA',
            )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
            theme = theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: 'AxisSettingsQA'),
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
            home: Scaffold(
              body: Builder(
                builder: (context) => Center(
                  child: TextButton(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (_) => AxisPreferences(
                        english: en,
                        mode: dark ? ThemeMode.dark : ThemeMode.light,
                        onLanguage: (_) {},
                        onTheme: (_) {},
                        isMac: mac,
                        localModelStatus: inventory,
                        candidateModelStatus: candidate,
                        workspaceSettings: workspace,
                      ),
                    ),
                    child: Text(en ? 'Synthetic settings preview' : '合成设置预览'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byType(TextButton));
      await tester.pumpAndSettle();
      final name =
          '${size.width.toInt()}-${dark ? 'dark' : 'light'}-${en ? 'en' : 'zh'}';
      Future<void> shot(String page) async {
        expect(tester.takeException(), isNull);
        if (qaDir.isEmpty) return;
        await tester.runAsync(() async {
          final boundary =
              root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final picture = await boundary.toImage(pixelRatio: 1);
          try {
            final png = await picture.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final dir = await Directory(qaDir).create(recursive: true);
            await File('${dir.path}/$name-$page.png')
                .writeAsBytes(png!.buffer.asUint8List());
          } finally {
            picture.dispose();
          }
        });
      }

      await shot('appearance');
      for (final page in [
        if (mac) ...['layout', 'connection', 'models'],
        'keyboard',
        'guide',
        'about',
      ]) {
        final nav = find.byKey(ValueKey('axis-settings-section-$page'));
        await tester.ensureVisible(nav);
        await tester.tap(nav);
        await tester.pumpAndSettle();
        if (page == 'guide') {
          final disclosure = find.byKey(
            const ValueKey('axis-settings-guide-disclosure'),
          );
          if (disclosure.evaluate().isNotEmpty) {
            await tester.tap(disclosure);
            await tester.pumpAndSettle();
          }
        }
        await shot(page);
        if (page == 'guide') {
          final phone = find.text(
            en ? 'Phone authorization & remote access' : '手机授权与异网连接',
          );
          expect(phone, findsOneWidget);
          expect(
            find.textContaining(en ? 'expires after 24 hours' : '有效期为 24 小时'),
            findsOneWidget,
          );
          expect(
            find.textContaining(en ? 'not enabled' : '异网远程连接尚未开放'),
            findsOneWidget,
          );
          await tester.ensureVisible(phone);
          await tester.pumpAndSettle();
          await shot('guide-authorization');
          final reconnect = find.text(
            en ? 'Network interrupted after pairing' : '配对后网络中断',
          );
          expect(reconnect, findsOneWidget);
          expect(
            find.textContaining(
              en ? 'Reconnect this authorization' : '重新连接（本次授权）',
            ),
            findsOneWidget,
          );
          if (mac) {
            expect(
              find.text(en ? 'Find a conversation' : '快速找到会话'),
              findsOneWidget,
            );
            expect(
              find.textContaining(
                en
                    ? 'Return opens the only matching conversation'
                    : '只有一个匹配会话时可按回车直达',
              ),
              findsOneWidget,
            );
            final link = find.byKey(
              const ValueKey('axis-settings-help-models'),
            );
            await tester.ensureVisible(link);
            await tester.pumpAndSettle();
            expect(link.hitTestable(), findsOneWidget);
            expect(
              find.textContaining(
                en ? 'does not mean you are signed in' : '不代表已登录',
              ),
              findsOneWidget,
            );
            final handle = tester.ensureSemantics();
            await tester.pump();
            expect(tester.getSemantics(link).flagsCollection.isButton, isTrue);
            handle.dispose();
            await shot('guide-models');
            await tester.tap(link);
            await tester.pumpAndSettle();
            expect(
              find.byKey(const ValueKey('axis-model-services-content')),
              findsOneWidget,
            );
            await tester.ensureVisible(nav);
            await tester.tap(nav);
            await tester.pumpAndSettle();
          } else {
            expect(
              find.byKey(const ValueKey('axis-settings-help-models')),
              findsNothing,
            );
          }
        }
        if (page == 'about') {
          final update = find.widgetWithText(
            OutlinedButton,
            en ? 'Check for updates' : '检查更新',
          );
          expect(update.hitTestable(), findsOneWidget);
          expect(
            find.textContaining('v0.0.0128').hitTestable(),
            findsOneWidget,
          );
          await tester.tap(update);
          await tester.pumpAndSettle();
          await shot('about-check-unconfigured');
        }
        if (page == 'models') {
          expect(find.text('Qwen · 0.5B'), findsOneWidget);
          expect(find.text(en ? 'Unknown' : '未知'), findsOneWidget);
          final last = find.text('tiny:2b');
          expect(last, findsOneWidget);
          await tester.ensureVisible(last);
          await tester.pumpAndSettle();
          expect(last.hitTestable(), findsOneWidget);
          await shot('models-scroll');
        }
      }
      if (mac) {
        await tester.tap(
          find.byKey(const ValueKey('axis-settings-search-open')),
        );
        await tester.pumpAndSettle();
        final search = find.byKey(const ValueKey('axis-settings-search-input'));
        await tester.enterText(search, en ? 'model' : '模型');
        await tester.pumpAndSettle();
        await shot('search-results');
        await tester.enterText(search, 'no_such_setting');
        await tester.pumpAndSettle();
        await shot('search-empty');
        await tester.enterText(search, en ? 'check for updates' : '检查更新');
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('axis-settings-search-result-update')),
        );
        await tester.pumpAndSettle();
        expect(
          find
              .widgetWithText(OutlinedButton, en ? 'Check for updates' : '检查更新')
              .hitTestable(),
          findsOneWidget,
        );
        await shot('search-target');
      }
      final done = find.widgetWithText(FilledButton, en ? 'Done' : '完成');
      expect(done.hitTestable(), findsOneWidget);
      await tester.tap(done);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('axis-preferences')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      inventory.dispose();
      api.close();
      candidate.dispose();
      workspace.dispose();
    });
  }
}
