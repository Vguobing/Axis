import 'dart:async';

import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/local_model_settings_presentation.dart';
import 'package:axis_client/local_model_status.dart';
import 'package:axis_client/local_workbench_candidate.dart';
import 'package:axis_client/preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'local_model_inventory_test.dart' show fixtureScope;
import 'local_model_status_test.dart' as inventory_fixture show Fake;
import 'local_workbench_candidate_test.dart' show CandidateFake, openCandidate;
import 'outbox_integration_test.dart' show MemoryStore;

const section = ValueKey('axis-settings-section-models');
const content = ValueKey('axis-model-services-content');

Future<void> openModelSettings(
  WidgetTester tester, {
  LocalModelStatusController? inventory,
  ValueNotifier<CandidateModelSettingsState>? candidate,
  bool english = false,
  Size size = const Size(1250, 900),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: AxisTheme.create(Brightness.dark),
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => AxisPreferences(
              english: english,
              mode: ThemeMode.dark,
              onTheme: (_) {},
              onLanguage: (_) {},
              isMac: true,
              localModelStatus: inventory,
              candidateModelStatus: candidate,
            ),
          ),
          child: const Text('Open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

void main() {
  const buildInfo = MethodChannel('axis/build-info');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(buildInfo, (call) async => null);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(buildInfo, null);
  });

  testWidgets(
    'DeepSeek setup consumes native availability only and stays read-only',
    (tester) async {
      const native = MethodChannel('axis/native-local-provider-v1');
      final methods = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(native, (call) async {
        methods.add(call.method);
        return {
          'version': 1,
          'source': 'mac-local-provider-registry-v1',
          'value': {'state': 'unavailable', 'reason': 'profileUnverified'},
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      final inventory = LocalModelStatusController();
      await openModelSettings(tester, inventory: inventory);
      expect(methods, isEmpty);
      await tester.tap(find.byKey(section));
      await tester.pumpAndSettle();
      expect(find.text('DeepSeek · 官方 API'), findsOneWidget);
      expect(find.text('待系统权限验证'), findsOneWidget);
      expect(methods, ['availability']);
      await tester.pump(const Duration(seconds: 2));
      expect(methods, ['availability']);
      expect(
        find.descendant(
          of: find.byKey(content),
          matching: find.byType(TextField),
        ),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox());
      inventory.dispose();
    },
  );

  testWidgets(
    'native availability is route-scoped and late result after close is discarded',
    (tester) async {
      const native = MethodChannel('axis/native-local-provider-v1');
      final methods = <String>[];
      final response = Completer<Object?>();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(native, (call) {
        methods.add(call.method);
        return response.future;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      final inventory = LocalModelStatusController();
      await openModelSettings(tester, inventory: inventory);
      await tester.tap(find.byKey(section));
      await tester.pumpAndSettle();
      expect(methods, ['availability']);
      await tester.tap(
        find.byKey(const ValueKey('axis-settings-section-appearance')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(section));
      await tester.pumpAndSettle();
      expect(methods, ['availability']);
      await tester.pumpWidget(const SizedBox());
      response.complete({
        'version': 1,
        'source': 'mac-local-provider-registry-v1',
        'value': {'state': 'unavailable', 'reason': 'profileUnverified'},
      });
      await tester.pumpAndSettle();
      expect(find.text('待系统权限验证'), findsNothing);
      expect(tester.takeException(), isNull);
      expect(methods, ['availability']);
      inventory.dispose();
    },
  );

  testWidgets(
    'unbound model settings are keyboard accessible, truthful and read-only at narrow width',
    (tester) async {
      final inventory = LocalModelStatusController();
      final candidate = ValueNotifier(CandidateModelSettingsState.none);
      await openModelSettings(
        tester,
        inventory: inventory,
        candidate: candidate,
        size: const Size(390, 700),
      );
      final nav = find.byKey(section);
      expect(nav, findsOneWidget);
      tester.widget<TextButton>(nav).focusNode!.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(content), findsOneWidget);
      expect(find.text('未连接'), findsOneWidget);
      expect(find.text('未知'), findsOneWidget);
      expect(find.text('未连接目录'), findsOneWidget);
      expect(find.text('没有已核实的目录来源。'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(content),
          matching: find.byType(FilledButton),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(content),
          matching: find.byType(TextButton),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byKey(content),
          matching: find.byType(TextField),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      inventory.dispose();
      candidate.dispose();
    },
  );

  testWidgets(
    'cached directory displays candidates and source, opening settings causes no read or refresh',
    (tester) async {
      final api = inventory_fixture.Fake(initialFresh: true);
      final inventory = LocalModelStatusController();
      var isCurrent = true;
      inventory.bind(api, fixtureScope(), () => isCurrent);
      await tester.pump();
      expect(api.calls, ['status']);
      await openModelSettings(tester, inventory: inventory);
      await tester.tap(find.byKey(section));
      await tester.pumpAndSettle();
      expect(find.text('已读取 3 项'), findsOneWidget);
      expect(find.text('alpha:7b'), findsOneWidget);
      expect(find.text('beta:14b'), findsOneWidget);
      expect(find.text('tiny:2b'), findsOneWidget);
      expect(find.text('不可选'), findsNWidgets(3));
      expect(find.textContaining('未测试'), findsNWidgets(3));
      expect(find.textContaining('Ollama 本机目录'), findsOneWidget);
      expect(find.text('未知'), findsOneWidget);
      expect(api.calls, ['status']);
      isCurrent = false;
      inventory.clear();
      await tester.pumpAndSettle();
      expect(find.text('未连接目录'), findsOneWidget);
      expect(find.text('alpha:7b'), findsNothing);
      expect(api.calls, ['status']);
      await tester.pumpWidget(const SizedBox());
      inventory.dispose();
      api.close();
    },
  );

  testWidgets(
    'candidate settings tracks pending, unknown, stale without overstating readiness; English fallback',
    (tester) async {
      final candidate = ValueNotifier(CandidateModelSettingsState.ready);
      await openModelSettings(tester, candidate: candidate, english: true);
      await tester.tap(find.byKey(section));
      await tester.pumpAndSettle();
      expect(find.text('Qwen · 0.5B'), findsOneWidget);
      expect(find.text('Runtime verified'), findsOneWidget);
      expect(
        find.textContaining('verified temporary candidate'),
        findsOneWidget,
      );
      expect(find.text('Unknown'), findsOneWidget);
      candidate.value = CandidateModelSettingsState.pending;
      await tester.pumpAndSettle();
      expect(find.text('Generating'), findsOneWidget);
      candidate.value = CandidateModelSettingsState.unknown;
      await tester.pumpAndSettle();
      expect(find.text('Outcome unconfirmed'), findsOneWidget);
      expect(find.text('Runtime verified'), findsNothing);
      candidate.value = CandidateModelSettingsState.connectionUnconfirmed;
      await tester.pumpAndSettle();
      expect(find.text('Connection unconfirmed'), findsOneWidget);
      expect(find.text('Qwen · 0.5B'), findsNothing);
      expect(find.text('Local candidate'), findsOneWidget);
      expect(find.textContaining('verified temporary candidate'), findsNothing);
      candidate.value = CandidateModelSettingsState.none;
      await tester.pumpAndSettle();
      expect(find.text('Qwen · 0.5B'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      candidate.dispose();
    },
  );

  test('candidate presentation does not infer verified readiness from raw/stale state', () async {
    final f = CandidateFake(MemoryStore());
    final state = CandidateWorkbenchState.parse(await f.candidateState(null));
    expect(
      candidateModelSettingsState(
        connected: true,
        verified: false,
        state: state,
        recoveryUnconfirmed: false,
      ),
      CandidateModelSettingsState.connectionUnconfirmed,
    );
    expect(
      candidateModelSettingsState(
        connected: true,
        verified: true,
        state: state,
        recoveryUnconfirmed: true,
      ),
      CandidateModelSettingsState.recoveryUnconfirmed,
    );
    expect(
      candidateModelSettingsState(
        connected: true,
        verified: true,
        state: state,
        recoveryUnconfirmed: false,
      ),
      CandidateModelSettingsState.ready,
    );
  });

  testWidgets(
    'ordinary verified candidate Workbench injects its actual status into settings',
    (tester) async {
      final f = CandidateFake(MemoryStore());
      await openCandidate(tester, f);
      await tester.tap(
        find.byKey(const ValueKey('axis-workspace-bottom-settings')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(section));
      await tester.pumpAndSettle();
      expect(find.text('Qwen · 0.5B'), findsOneWidget);
      expect(find.text('运行已核实'), findsOneWidget);
      expect(find.textContaining('已核实的临时候选连接'), findsOneWidget);
      expect(f.posts, 0);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
