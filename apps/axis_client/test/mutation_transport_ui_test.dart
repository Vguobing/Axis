import 'package:axis_client/axis_api.dart';
import 'package:axis_client/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'workbench_test.dart' show WorkbenchFake;

class RecoveryFake extends WorkbenchFake {
  RecoveryFake() : super('http://127.0.0.1:8788');
  final Map<String, Json> saved = {};
  final List<String> lookedUp = [];
  String nextFailure = '';
  bool failState = false;

  @override
  Future<Json> health() async => {
    'protocol': 1,
    'mode': 'local-demo-marker',
    'capabilities': ['workbench-v1', 'request-recovery-v1'],
  };

  @override
  Future<Json?> workspaceReceipt(
    String kind,
    String target,
    String payload,
    String requestId,
  ) async {
    lookedUp.add(requestId);
    return saved[requestId];
  }

  @override
  Future<Json> sendMessage(String sid, String body, String key) async {
    final failure = nextFailure;
    nextFailure = '';
    if (failure == 'rejected') {
      requestKeys.add(key);
      throw const AxisApiError(400, 'invalid_field', 'Body rejected');
    }
    if (failure == 'unknown') {
      requestKeys.add(key);
      throw const AxisApiError(500, 'internal', 'Unknown');
    }
    final result = await super.sendMessage(sid, body, key);
    saved[key] = result;
    if (failure == 'wrongReceipt') {
      return {...result, 'sessionId': 'wrong-target'};
    }
    if (failure == 'lost') {
      throw const AxisApiError(500, 'internal', 'Lost reply');
    }
    if (failure == 'stale') failState = true;
    return result;
  }

  @override
  Future<Json> stateFor(String? id) async {
    if (failState) {
      failState = false;
      throw const AxisApiError(500, 'internal', 'Refresh lost');
    }
    return super.stateFor(id);
  }
}

class DecisionRecoveryFake extends RecoveryFake {
  Json? decision;
  String? key;
  bool holdStaleSnapshot = false;
  @override
  Future<Json?> decisionReceipt(
    Json action,
    String choice,
    String decisionId,
  ) async => decisionId == key ? decision : null;
  @override
  Future<Json> decide(Json action, String choice, String decisionId) async {
    key = decisionId;
    decision = await super.decide(action, choice, decisionId);
    holdStaleSnapshot = true;
    throw const AxisApiError(500, 'internal', 'lost decision reply');
  }

  @override
  Future<Json> stateFor(String? id) async {
    final state = await super.stateFor(id);
    if (!holdStaleSnapshot) return state;
    List<Json> staleCards = cards
        .map((a) => {...a, 'status': 'pending', 'effectCount': 0})
        .toList();
    return {
      ...state,
      'actions': staleCards,
      'workbench': {...state['workbench'] as Json, 'actions': staleCards},
    };
  }
}

Future<RecoveryFake> open(WidgetTester tester, {RecoveryFake? instance}) async {
  tester.view.physicalSize = const Size(1250, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final fake = instance ?? RecoveryFake();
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
  return fake;
}

final composer = find.byKey(const ValueKey('composer'));
final send = find.byKey(const ValueKey('send'));
Future<void> submit(WidgetTester tester, String text) async {
  await tester.enterText(composer, text);
  await tester.pump();
  await tester.tap(send);
  await tester.pumpAndSettle();
}

Future<void> refresh(WidgetTester tester) async {
  await tester.tap(find.byTooltip('刷新主机'));
  await tester.pumpAndSettle();
}

Future<void> finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets(
    'lost reply recovers exact committed request without another mutation',
    (tester) async {
      final fake = await open(tester);
      fake.nextFailure = 'lost';
      await submit(tester, '恢复原请求');
      expect(fake.requestKeys.length, 1);
      expect(fake.msgs.length, 3);
      final key = fake.requestKeys.single;
      await refresh(tester);
      expect(fake.requestKeys.length, 1); // refresh is read-only
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(fake.requestKeys.length, 1);
      expect(fake.lookedUp, [key, key]);
      expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
      expect(fake.msgs.length, 3);
      await finish(tester);
    },
  );
  testWidgets('commit receipt survives failure of subsequent refresh', (
    tester,
  ) async {
    final fake = await open(tester);
    fake.nextFailure = 'stale';
    await submit(tester, '已提交刷新失败');
    expect(fake.requestKeys.length, 1);
    expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
    expect(find.textContaining('主机已确认提交'), findsWidgets);
    await refresh(tester);
    expect(find.text('已提交刷新失败'), findsOneWidget);
    expect(fake.requestKeys.length, 1);
    await finish(tester);
  });
  testWidgets(
    'first explicit rejection retains editable draft, later rejection cannot erase unknown',
    (tester) async {
      final fake = await open(tester);
      fake.nextFailure = 'rejected';
      await submit(tester, '错误可编辑');
      expect(tester.widget<TextField>(composer).controller!.text, '错误可编辑');
      await refresh(tester);
      expect(tester.widget<TextField>(composer).readOnly, false);
      fake.nextFailure = 'unknown';
      await submit(tester, '不确定的原请求');
      final secondKey = fake.requestKeys.last;
      expect(secondKey, isNot(fake.requestKeys.first));
      await refresh(tester);
      fake.nextFailure = 'rejected';
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(fake.requestKeys.last, secondKey);
      await refresh(tester);
      expect(tester.widget<TextField>(composer).readOnly, true);
      expect(tester.widget<TextField>(composer).controller!.text, '不确定的原请求');
      await finish(tester);
    },
  );
  testWidgets('malformed wrong-target receipt keeps original message locked', (
    tester,
  ) async {
    final fake = await open(tester);
    fake.nextFailure = 'wrongReceipt';
    await submit(tester, '不能错误确认');
    expect(tester.widget<TextField>(composer).readOnly, true);
    expect(tester.widget<TextField>(composer).controller!.text, '不能错误确认');
    expect(fake.requestKeys.length, 1);
    await refresh(tester);
    await tester.tap(send);
    await tester.pumpAndSettle();
    expect(fake.requestKeys.length, 1);
    expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
    await finish(tester);
  });
  testWidgets(
    'confirmed decision with stale pending snapshot never enables opposite intent',
    (tester) async {
      final fake = DecisionRecoveryFake();
      await open(tester, instance: fake);
      await tester.tap(find.text('创建演练审批'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '批准'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '确认'));
      await tester.pumpAndSettle();
      expect(fake.cards.single['effectCount'], 1);
      await refresh(tester);
      // Receipt is committed but the earlier snapshot still says pending.
      // The original key stays locked, and the UI cannot offer Reject.
      expect(find.text('待核实'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, '拒绝'), findsNothing);
      expect(find.text('等待你的决定 · 尚未执行'), findsNothing);
      fake.holdStaleSnapshot = false;
      await refresh(tester);
      expect(find.text('已执行标记'), findsOneWidget);
      expect(fake.cards.single['effectCount'], 1);
      await finish(tester);
    },
  );
}
