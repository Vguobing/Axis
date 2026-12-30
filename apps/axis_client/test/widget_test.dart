import 'package:axis_client/axis_api.dart';
import 'package:axis_client/main.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeApi extends AxisApi {
  FakeApi(super.address);
  bool approved = false;
  bool rejected = false;
  int lastSeq = 1;
  final String role = 'admin';
  Json a(String id, String s, int count) => {
    'id': id,
    'title': 'Demo marker $id',
    'revision': 1,
    'digest': '0' * 64,
    'status': s,
    'effectCount': count,
  };
  @override
  Future<Json> health() async => {'protocol': 1, 'mode': 'local-demo-marker'};
  @override
  Future<Json> state() async => {
    'device': {'id': 'test', 'name': 'Fake host', 'role': role},
    'sequence': lastSeq,
    'events': [],
    'actions': [
      a('A', rejected ? 'rejected' : 'pending', 0),
      a('B', approved ? 'succeeded' : 'pending', approved ? 1 : 0),
    ],
  };
  @override
  Future<Json> devices() async => {'devices': []};
  @override
  Future<Json> decide(Json action, String choice, String decisionId) async {
    if (action['id'] == 'A') rejected = choice == 'reject';
    if (action['id'] == 'B') approved = choice == 'approve';
    lastSeq++;
    // Match the real host's exact receipt, not merely an optimistic status.
    return a(
      action['id'] as String,
      choice == 'approve' ? 'succeeded' : 'rejected',
      choice == 'approve' ? 1 : 0,
    );
  }
}

void main() {
  test('only loopback is accepted and decision keys are unique', () {
    expect(() => AxisApi('https://127.0.0.1:8788'), throwsFormatException);
    expect(() => AxisApi('http://example.com:8788'), throwsFormatException);
    expect(() => AxisApi('http://127.0.0.1:8788/evil'), throwsFormatException);
    expect(newDecisionId(), isNot(newDecisionId()));
  });
  testWidgets('Chinese & English and mobile navigation render', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      AxisApp(
        requireManagedHostProof: false,
        autoLaunchLocalHost: false,
        apiFactory: FakeApi.new,
        useNativeCredential: false,
      ),
    );
    expect(find.text('连接天枢'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('EN'));
    await tester.pump();
    expect(find.text('Connect to Axis'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  testWidgets('desktop confirmation and state update via fake API', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      AxisApp(
        requireManagedHostProof: false,
        autoLaunchLocalHost: false,
        apiFactory: FakeApi.new,
        useNativeCredential: false,
      ),
    );
    await tester.enterText(find.byType(TextField).at(1), 'fake-test-token');
    await tester.tap(find.widgetWithText(FilledButton, '连接'));
    await tester.pumpAndSettle();
    expect(find.text('已同步'), findsOneWidget);
    expect(find.text('待审批'), findsNWidgets(2));
    await tester.tap(find.widgetWithText(OutlinedButton, '拒绝').first);
    await tester.pumpAndSettle();
    expect(find.text('确认拒绝'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '确认'));
    await tester.pumpAndSettle();
    expect(find.text('已拒绝'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '批准').last);
    await tester.pumpAndSettle();
    expect(find.text('确认批准'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '确认'));
    await tester.pumpAndSettle();
    expect(find.text('已执行标记'), findsOneWidget);
    expect(find.text('执行次数: 1 · Rev 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
