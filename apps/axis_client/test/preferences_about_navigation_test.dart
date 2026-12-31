// Synthetic build-info only: no publisher, network, host or installed app.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/local_model_settings_presentation.dart';
import 'package:axis_client/preferences.dart';
import 'package:axis_client/workspace_settings.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'workbench_adaptive_layout_test.dart' show focusByTab;

const _dir = String.fromEnvironment('AXIS_SETTINGS_QA_DIR');
const _about = ValueKey('axis-settings-section-about');
const _guide = ValueKey('axis-settings-section-guide');
const _appearance = ValueKey('axis-settings-section-appearance');
const _buildInfo = MethodChannel('axis/build-info');
const _metadata = {
  'version': '0.0.164',
  'build': '164',
  'channel': 'local-development',
  'revision': '0123456789abcdef0123456789abcdef01234567',
};

class _Fixture {
  _Fixture({
    required this.size,
    this.mac = true,
    this.english = false,
    this.dark = true,
    this.scale = 1,
  });
  final Size size;
  final bool mac, english, dark;
  final double scale;
  final root = GlobalKey();
  final controller = WorkspaceSettingsController();
  final candidate = ValueNotifier(CandidateModelSettingsState.none);
  final calls = <String>[];
  Completer<Object?>? pending;
  String tr(String zh, String en) => english ? en : zh;
  Finder get check =>
      find.widgetWithText(OutlinedButton, tr('检查更新', 'Check for updates'));
  Finder get done => find.widgetWithText(FilledButton, tr('完成', 'Done'));
  Future<void> mount(WidgetTester tester) async {
    final owner = Object();
    if (mac) {
      controller.attach(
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
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_buildInfo, (call) async {
      calls.add(call.method);
      if (call.method == 'get') return _metadata;
      if (call.method == 'checkUpdate') {
        return (pending = Completer<Object?>()).future;
      }
      fail('Unexpected build-info method: ${call.method}');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_buildInfo, null));
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var theme = AxisTheme.create(dark ? Brightness.dark : Brightness.light);
    if (_dir.isNotEmpty) {
      await tester.runAsync(() async {
        final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
        if (await font.exists()) {
          await (FontLoader(
            'AxisAboutQA',
          )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
          theme = theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: 'AxisAboutQA'),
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
                    mode: dark ? ThemeMode.dark : ThemeMode.light,
                    isMac: mac,
                    onLanguage: (_) {},
                    onTheme: (_) {},
                    workspaceSettings: controller,
                    candidateModelStatus: candidate,
                  ),
                ),
                child: const Text('Synthetic settings'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Synthetic settings'));
    await tester.pumpAndSettle();
  }

  Future<void> shot(WidgetTester tester, String name) async {
    if (_dir.isEmpty) return;
    await tester.runAsync(() async {
      final boundary =
          root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage();
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      await Directory(_dir).create(recursive: true);
      await File('$_dir/$name.png').writeAsBytes(png!.buffer.asUint8List());
      image.dispose();
    });
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.tap(done);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    candidate.dispose();
    controller.dispose();
  }
}

void main() {
  for (final (size, mac, english, dark) in [
    (const Size(560, 260), true, false, true),
    (const Size(320, 620), true, true, true),
    (const Size(390, 620), false, false, false),
  ]) {
    testWidgets(
      'bounded navigation ${size.width}x${size.height} at enlarged text',
      (tester) async {
        final f = _Fixture(
          size: size,
          mac: mac,
          english: english,
          dark: dark,
          scale: 1.8,
        );
        await f.mount(tester);
        expect(f.calls, isEmpty);
        final about = find.byKey(_about);
        expect(about, findsOneWidget);
        expect(
          find.byTooltip(f.tr('关于与更新', 'About & updates')),
          findsOneWidget,
        );
        // Traverse using genuine keyboard focus; the bounded scroll container
        // reveals a previously clipped navigation destination.
        await focusByTab(tester, _about);
        await tester.pumpAndSettle();
        expect(about.hitTestable(), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('axis-settings-page-about')),
          findsOneWidget,
        );
        expect(f.calls, ['get']);
        expect(f.done.hitTestable(), findsOneWidget);
        final version = find.textContaining('v0.0.0164');
        await tester.ensureVisible(version);
        await tester.pumpAndSettle();
        expect(version.hitTestable(), findsOneWidget);
        await f.shot(
          tester,
          'about-version-large-${size.width.toInt()}-${size.height.toInt()}',
        );
        await tester.ensureVisible(f.check);
        await tester.pumpAndSettle();
        expect(f.check.hitTestable(), findsOneWidget);
        await f.shot(
          tester,
          'about-large-${size.width.toInt()}-${size.height.toInt()}',
        );
        await tester.tap(f.check);
        await tester.pump();
        expect(f.calls, ['get', 'checkUpdate']);
        f.pending!.complete({'state': 'unconfigured'});
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.text(
            f.tr(
              '未配置可信更新渠道；不会自动下载或安装。',
              'No trusted update channel configured; no automatic download or installation.',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await f.shot(
          tester,
          'about-unconfigured-large-${size.width.toInt()}-${size.height.toInt()}',
        );
        await f.dispose(tester);
      },
    );
  }

  testWidgets(
    'direct About and Help link retain exact explicit, single-flight update state',
    (tester) async {
      final f = _Fixture(
        size: const Size(1050, 760),
        english: true,
        dark: false,
      );
      await f.mount(tester);
      expect(find.byKey(_about).hitTestable(), findsOneWidget);
      await tester.tap(find.byKey(_guide));
      await tester.pumpAndSettle();
      expect(
        f.calls,
        isEmpty,
        reason: 'Help must not check updates or fetch version',
      );
      expect(f.check, findsNothing);
      final link = find.byKey(const ValueKey('axis-settings-help-about'));
      await tester.ensureVisible(link);
      await tester.tap(link);
      await tester.pumpAndSettle();
      expect(f.calls, ['get']);
      expect(find.textContaining('v0.0.0164').hitTestable(), findsOneWidget);
      expect(find.textContaining('0123456789ab'), findsOneWidget);
      expect(f.check.hitTestable(), findsOneWidget);
      expect(find.text('Not checked'), findsOneWidget);
      const states = [
        (
          'unconfigured',
          'No trusted update channel configured; no automatic download or installation.',
        ),
        ('unknown', 'Update channel could not be verified.'),
        ('newer', 'Verified new version: v0.0.0165 · Build 165'),
        ('current', 'Current version verified: v0.0.0164'),
        ('unsupported', 'Requires OS 99.0 or later.'),
      ];
      for (final (state, expected) in states) {
        await tester.tap(f.check);
        await tester.pump();
        final count = f.calls.length;
        expect(find.text('Checking'), findsOneWidget);
        expect(tester.widget<OutlinedButton>(f.check).onPressed, isNull);
        await tester.tap(f.check);
        await tester.pump();
        expect(f.calls.length, count);
        // A pending native call remains single-flight across navigation.
        await tester.tap(find.byKey(_appearance));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(_about));
        await tester.pumpAndSettle();
        expect(f.calls.length, count);
        expect(tester.widget<OutlinedButton>(f.check).onPressed, isNull);
        final build = state == 'current' ? '164' : '165';
        f.pending!.complete(
          state == 'unknown' || state == 'unconfigured'
              ? {'state': state}
              : {
                  'state': state,
                  'version': 'v0.0.0$build',
                  'build': build,
                  'minOS': '99.0',
                  'notesZh': '合成更新说明',
                  'notesEn': 'Synthetic update note',
                },
        );
        await tester.pumpAndSettle();
        expect(find.text(expected), findsOneWidget);
        expect(tester.widget<OutlinedButton>(f.check).onPressed, isNotNull);
        expect(
          find.text('Synthetic update note'),
          state == 'unknown' || state == 'unconfigured'
              ? findsNothing
              : findsOneWidget,
        );
        await f.shot(tester, 'about-state-$state');
      }
      expect(f.calls, ['get', for (var i = 0; i < 5; i++) 'checkUpdate']);
      expect(find.textContaining('Download'), findsNothing);
      expect(find.textContaining('Install now'), findsNothing);
      expect(tester.takeException(), isNull);
      await f.dispose(tester);
    },
  );
}
