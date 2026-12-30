import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/connection_presentation.dart';
import 'package:axis_client/main.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'workbench_test.dart' show WorkbenchFake;

const qaDir = String.fromEnvironment('AXIS_CONNECT_QA_DIR');
const credentialChannel = MethodChannel('axis/credential'),
    hostChannel = MethodChannel('axis/local-host');
const sentinel = 'UNTRUSTED_SYNTHETIC_ERROR';
final connect = find.byKey(const ValueKey('axis-connect-primary'));
final feedback = find.byKey(const ValueKey('axis-connection-feedback'));

class PhaseFake extends WorkbenchFake {
  PhaseFake(this.trace) : super('http://127.0.0.1:8788');
  final List<String> trace;
  Object? healthError, proofError, pairError, syncError;
  Completer<Json>? healthGate;
  bool badProtocol = false;
  @override
  Future<Json> health() async {
    trace.add('health');
    if (healthGate != null) return healthGate!.future;
    if (healthError case final error?) throw error;
    return {
      'protocol': badProtocol ? 2 : 1,
      'mode': 'local-demo-marker',
      'capabilities': ['host-proof-v1'],
    };
  }

  @override
  Future<void> verifyAdminHost(String value, Json health) async {
    trace.add('proof');
    if (proofError case final error?) throw error;
  }

  @override
  void setToken(String value) {
    trace.add('set-token');
    super.setToken(value);
  }

  @override
  Future<Json> pair(String code, String name) async {
    trace.add('pair');
    if (pairError case final error?) throw error;
    return {'id': 'synthetic-device'};
  }

  @override
  Future<Json> stateFor(String? id) async {
    trace.add('state');
    if (syncError case final error?) throw error;
    return super.stateFor(id);
  }
}

class Fixture {
  Fixture({
    this.size = const Size(1250, 850),
    this.en = false,
    this.dark = true,
    this.evidence = false,
  });
  final Size size;
  final bool en, dark;
  Object? evidence;
  Object? promptError;
  String? promptValue = 'synthetic-token', restoreValue;
  Map<String, dynamic>? authStatus = {'state': 'not_requested'};
  bool commit = true;
  String launchState = 'requested';
  final trace = <String>[];
  late final api = PhaseFake(trace);
  final root = GlobalKey();
  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(hostChannel, (call) async {
      trace.add('launch');
      return {'state': launchState};
    });
    messenger.setMockMethodCallHandler(credentialChannel, (call) async {
      trace.add(call.method);
      switch (call.method) {
        case 'rememberedStatus':
          return evidence;
        case 'restoreRemembered':
          return restoreValue;
        case 'prompt':
          if (promptError case final error?) throw error;
          return promptValue;
        case 'commitRemembered':
          return commit;
        case 'authorizationStatus':
          return authStatus;
        case 'forgetRemembered':
          evidence = false;
          return true;
        default:
          return null;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(hostChannel, null));
    addTearDown(
      () => messenger.setMockMethodCallHandler(credentialChannel, null),
    );
    var theme = AxisTheme.create(dark ? Brightness.dark : Brightness.light);
    if (qaDir.isNotEmpty) {
      await tester.runAsync(() async {
        final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
        if (await font.exists()) {
          await (FontLoader(
            'AxisConnectQA',
          )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
          theme = theme.copyWith(
            textTheme: theme.textTheme.apply(fontFamily: 'AxisConnectQA'),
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
          theme: theme,
          debugShowCheckedModeBanner: false,
          home: AxisHome(
            english: en,
            integratedMacChrome: true,
            onLanguage: (_) {},
            mode: dark ? ThemeMode.dark : ThemeMode.light,
            onTheme: (_) {},
            apiFactory: (_) => api,
            useNativeCredential: true,
            initialAddress: 'http://127.0.0.1:8788',
            requireManagedHostProof: true,
            autoLaunchLocalHost: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (qaDir.isNotEmpty) {
      await tester.runAsync(() async {
        await precacheImage(
          const AssetImage('assets/axis_mark.png'),
          root.currentContext!,
        );
      });
      await tester.pumpAndSettle();
    }
  }

  Future<void> clickConnect(WidgetTester tester) async {
    await tester.ensureVisible(connect);
    await tester.tap(connect);
    await tester.pumpAndSettle();
  }

  Future<void> pairing(WidgetTester tester) async {
    final options = find.byKey(const ValueKey('axis-connection-options'));
    await tester.ensureVisible(options);
    await tester.tap(options);
    await tester.pumpAndSettle();
    final toggle = find.byType(SwitchListTile);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
  }

  Future<void> shot(WidgetTester tester, String name) async {
    expect(tester.takeException(), isNull);
    if (qaDir.isEmpty) return;
    await tester.runAsync(() async {
      final img =
          await (root.currentContext!.findRenderObject()
                  as RenderRepaintBoundary)
              .toImage();
      try {
        final png = await img.toByteData(format: ui.ImageByteFormat.png);
        await Directory(qaDir).create(recursive: true);
        await File(
          '$qaDir/${size.width.toInt()}-${en ? 'en' : 'zh'}-${dark ? 'dark' : 'light'}-$name.png',
        ).writeAsBytes(png!.buffer.asUint8List());
      } finally {
        img.dispose();
      }
    });
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'typed evidence, phase mappings are fixed, reject unknown raw messages',
    () {
      expect(rememberedEvidence(true), RememberedAuthorizationEvidence.found);
      expect(
        rememberedEvidence(false),
        RememberedAuthorizationEvidence.notFound,
      );
      for (final raw in [
        null,
        'true',
        1,
        {'saved': true},
      ]) {
        expect(
          rememberedEvidence(raw),
          RememberedAuthorizationEvidence.unknown,
        );
      }
      expect(
        classifyConnectionIssue(
          ConnectionPhase.endpoint,
          FormatException(sentinel),
          paired: false,
        ),
        ConnectionIssueKind.invalidEndpoint,
      );
      expect(
        classifyConnectionIssue(
          ConnectionPhase.health,
          TimeoutException(sentinel),
          paired: false,
        ),
        ConnectionIssueKind.hostTimeout,
      );
      expect(
        classifyConnectionIssue(
          ConnectionPhase.health,
          FormatException(sentinel),
          paired: false,
        ),
        ConnectionIssueKind.incompatibleHost,
      );
      expect(
        classifyConnectionIssue(
          ConnectionPhase.credential,
          PlatformException(code: 'token_file', message: sentinel),
          paired: false,
        ),
        ConnectionIssueKind.credentialFile,
      );
      expect(
        classifyConnectionIssue(
          ConnectionPhase.proof,
          const AxisApiError(400, 'invalid_token', sentinel),
          paired: false,
        ),
        ConnectionIssueKind.tokenFormat,
      );
      expect(
        classifyConnectionIssue(
          ConnectionPhase.proof,
          const AxisApiError(403, 'unverified_host', sentinel),
          paired: false,
        ),
        ConnectionIssueKind.hostIdentity,
      );
      expect(
        classifyConnectionIssue(
          ConnectionPhase.proof,
          const AxisApiError(409, 'journal_mismatch', sentinel),
          paired: false,
        ),
        ConnectionIssueKind.journalIdentity,
      );
      expect(
        classifyConnectionIssue(
          ConnectionPhase.pairSubmit,
          const AxisApiError(401, 'invalid_pair_code', sentinel),
          paired: false,
        ),
        ConnectionIssueKind.pairCodeRejected,
      );
      expect(
        classifyConnectionIssue(
          ConnectionPhase.pairSubmit,
          TimeoutException(sentinel),
          paired: false,
        ),
        ConnectionIssueKind.pairOutcomeUnknown,
      );
      expect(
        classifyConnectionIssue(
          ConnectionPhase.authenticatedSync,
          TimeoutException(sentinel),
          paired: true,
        ),
        ConnectionIssueKind.pairAcceptedSyncIncomplete,
      );
      for (final issue in ConnectionIssueKind.values) {
        for (final en in [false, true]) {
          final copy = connectionIssueCopy(issue, en);
          expect(copy.title, isNotEmpty);
          expect(copy.detail, isNotEmpty);
          expect(copy.detail, isNot(contains(sentinel)));
        }
      }
      expect(hostLaunchEvidence('requested', false).title, contains('尚未验证'));
      expect(
        hostLaunchEvidence('requested', true).title,
        contains('not verified'),
      );
    },
  );
  for (final (name, size, en, dark, evidence) in [
    ('first', const Size(1250, 850), false, true, false),
    ('saved', const Size(720, 760), true, false, true),
    ('unknown', const Size(390, 650), false, false, null),
    ('small', const Size(320, 520), true, true, false),
  ]) {
    testWidgets('connection visual $name ${size.width}', (tester) async {
      final f = Fixture(size: size, en: en, dark: dark, evidence: evidence);
      await f.mount(tester);
      expect(f.trace.toSet(), {'rememberedStatus', 'launch'});
      expect(
        find.byKey(const ValueKey('axis-connect-primary')),
        findsOneWidget,
      );
      expect(
        find.text(rememberedEvidenceLabel(rememberedEvidence(evidence), en)),
        findsOneWidget,
      );
      expect(
        find.text(hostLaunchEvidence('requested', en).title),
        findsOneWidget,
      );
      await tester.ensureVisible(connect);
      await tester.pumpAndSettle();
      await f.shot(tester, name);
      f.api.healthError = TimeoutException(sentinel);
      await f.clickConnect(tester);
      expect(f.trace.where((x) => x == 'health'), hasLength(1));
      expect(f.trace, isNot(contains('restoreRemembered')));
      expect(f.trace, isNot(contains('prompt')));
      expect(
        find.text(
          connectionIssueCopy(ConnectionIssueKind.hostTimeout, en).title,
        ),
        findsOneWidget,
      );
      expect(find.textContaining(sentinel), findsNothing);
      await tester.ensureVisible(feedback);
      await tester.pumpAndSettle();
      await f.shot(tester, 'timeout');
      await f.dispose(tester);
    }, skip: !Platform.isMacOS);
  }
  testWidgets(
    'pending health shows real progress, does not read token, and one primary survives resize',
    (tester) async {
      final f = Fixture(size: const Size(390, 500));
      f.api.healthGate = Completer<Json>();
      f.promptValue = null;
      await f.mount(tester);
      expect(connect.hitTestable(), findsOneWidget);
      await tester.tap(connect);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(find.text('正在检查本地主机…'), findsOneWidget);
      expect(f.trace.where((x) => x == 'health'), hasLength(1));
      expect(f.trace, isNot(contains('restoreRemembered')));
      expect(f.trace, isNot(contains('prompt')));
      expect(tester.widget<FilledButton>(connect).onPressed, isNull);
      tester.view.physicalSize = const Size(1250, 850);
      await tester.pump(const Duration(milliseconds: 80));
      expect(connect, findsOneWidget);
      expect(tester.takeException(), isNull);
      tester.view.physicalSize = const Size(390, 500);
      await tester.pump(const Duration(milliseconds: 80));
      expect(connect.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      f.api.healthGate!.complete({
        'protocol': 1,
        'mode': 'local-demo-marker',
        'capabilities': ['host-proof-v1'],
      });
      await tester.pumpAndSettle();
      expect(
        f.trace,
        containsAllInOrder(['health', 'restoreRemembered', 'prompt']),
      );
      expect(f.trace, isNot(contains('proof')));
      expect(find.text('本次未提供授权'), findsOneWidget);
      await f.dispose(tester);
    },
    skip: !Platform.isMacOS,
  );
  testWidgets(
    'proof failure cannot submit token, sync, or commit and keeps only fixed error copy',
    (tester) async {
      final f = Fixture();
      f.api.proofError = const AxisApiError(403, 'unverified_host', sentinel);
      await f.mount(tester);
      await f.clickConnect(tester);
      expect(
        f.trace,
        containsAllInOrder([
          'health',
          'restoreRemembered',
          'prompt',
          'proof',
          'discardRemembered',
        ]),
      );
      expect(f.trace, isNot(contains('set-token')));
      expect(f.trace, isNot(contains('state')));
      expect(f.trace, isNot(contains('commitRemembered')));
      expect(find.text('主机身份未通过验证'), findsOneWidget);
      expect(find.textContaining('尚未提交管理员令牌'), findsOneWidget);
      expect(find.textContaining(sentinel), findsNothing);
      await f.shot(tester, 'identity-failure');
      await f.dispose(tester);
    },
    skip: !Platform.isMacOS,
  );
  testWidgets(
    'native file error and no credential stay disconnected, never proof/bearer',
    (tester) async {
      final f = Fixture();
      f.promptError = PlatformException(code: 'token_file', message: sentinel);
      await f.mount(tester);
      await f.clickConnect(tester);
      expect(find.text('未能安全读取令牌文件'), findsOneWidget);
      expect(find.textContaining(sentinel), findsNothing);
      expect(f.trace, isNot(contains('proof')));
      // Each attempt has fresh client lifecycle. Mock only, no live host.
      f.promptError = null;
      f.promptValue = null;
      await f.clickConnect(tester);
      expect(find.text('本次未提供授权'), findsOneWidget);
      expect(f.trace.isEmpty, isFalse);
      expect(f.trace, isNot(contains('proof')));
      expect(f.trace, isNot(contains('set-token')));
      await f.dispose(tester);
    },
    skip: !Platform.isMacOS,
  );
  testWidgets(
    'unknown pair and accepted pair with sync failure never automatically repost',
    (tester) async {
      final f = Fixture();
      f.api.pairError = TimeoutException(sentinel);
      await f.mount(tester);
      await f.pairing(tester);
      await f.clickConnect(tester);
      expect(f.trace.where((x) => x == 'pair'), hasLength(1));
      expect(find.text('原配对结果待确认'), findsOneWidget);
      expect(find.textContaining('不要重复提交原配对码'), findsOneWidget);
      await tester.pump(const Duration(seconds: 8));
      await tester.pumpAndSettle();
      expect(f.trace.where((x) => x == 'pair'), hasLength(1));
      expect(f.trace, isNot(contains('commitRemembered')));
      await f.shot(tester, 'pair-unknown');
      await f.dispose(tester);
      final accepted = Fixture();
      accepted.api.syncError = TimeoutException(sentinel);
      await accepted.mount(tester);
      await accepted.pairing(tester);
      await accepted.clickConnect(tester);
      expect(
        accepted.trace,
        containsAllInOrder(['health', 'prompt', 'pair', 'state']),
      );
      expect(find.text('已接受配对，记录尚未同步'), findsOneWidget);
      expect(accepted.trace, isNot(contains('commitRemembered')));
      await tester.pump(const Duration(seconds: 8));
      expect(accepted.trace.where((x) => x == 'pair'), hasLength(1));
      await accepted.dispose(tester);
    },
    skip: !Platform.isMacOS,
  );
  testWidgets(
    'verified auth but sync error differs from proof and does not commit bookmark',
    (tester) async {
      final f = Fixture();
      f.api.syncError = TimeoutException(sentinel);
      await f.mount(tester);
      await f.clickConnect(tester);
      expect(
        f.trace,
        containsAllInOrder([
          'health',
          'prompt',
          'proof',
          'set-token',
          'state',
          'discardRemembered',
        ]),
      );
      expect(f.trace, isNot(contains('commitRemembered')));
      expect(find.text('未能核实会话状态'), findsOneWidget);
      expect(find.textContaining('授权可能已提交'), findsOneWidget);
      await f.shot(tester, 'sync-failure');
      await f.dispose(tester);
    },
    skip: !Platform.isMacOS,
  );
  testWidgets(
    'found authorization requires explicit forget, absence changes only after confirmation',
    (tester) async {
      final f = Fixture(evidence: true);
      await f.mount(tester);
      final forget = find.byKey(const ValueKey('axis-connect-forget'));
      await tester.ensureVisible(forget);
      await tester.tap(forget);
      await tester.pumpAndSettle();
      expect(f.trace, isNot(contains('forgetRemembered')));
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(f.trace, isNot(contains('forgetRemembered')));
      await tester.tap(forget);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '取消记住'));
      await tester.pumpAndSettle();
      expect(f.trace.where((x) => x == 'forgetRemembered'), hasLength(1));
      expect(find.text('未发现已保存的授权记录'), findsOneWidget);
      expect(f.trace, isNot(contains('restoreRemembered')));
      expect(f.trace, isNot(contains('health')));
      await f.dispose(tester);
    },
    skip: !Platform.isMacOS,
  );
  testWidgets(
    'optional saved state without positive metadata is not a successful remember claim',
    (tester) async {
      final f = Fixture(evidence: null);
      f.authStatus = {'state': 'saved'};
      await f.mount(tester);
      await f.clickConnect(tester);
      expect(
        f.trace,
        containsAllInOrder([
          'health',
          'prompt',
          'proof',
          'set-token',
          'state',
          'commitRemembered',
        ]),
      );
      expect(find.textContaining('本机授权保存状态未确认'), findsOneWidget);
      expect(find.textContaining('已记住本机令牌文件授权'), findsNothing);
      await f.dispose(tester);
    },
    skip: !Platform.isMacOS,
  );
  testWidgets(
    'optional commit true with not_requested does not display saved authorization',
    (tester) async {
      final f = Fixture();
      f.authStatus = {'state': 'not_requested'};
      await f.mount(tester);
      await f.clickConnect(tester);
      expect(
        f.trace,
        containsAllInOrder([
          'health',
          'prompt',
          'proof',
          'set-token',
          'state',
          'commitRemembered',
        ]),
      );
      expect(find.textContaining('本次连接未记住令牌文件'), findsOneWidget);
      expect(find.textContaining('已记住本机令牌文件授权'), findsNothing);
      await f.dispose(tester);
    },
    skip: !Platform.isMacOS,
  );
}
