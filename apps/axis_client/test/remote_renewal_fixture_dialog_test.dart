import 'package:axis_client/axis_api.dart';
import 'package:axis_client/remote_admin_v2.dart';
import 'package:axis_client/remote_contract.dart';
import 'package:axis_client/remote_devices_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const actor = 'remote-01234567-89ab-4cde-8fab-0123456789ab';
const now = 1800000000000;
final identity = RemoteAdminV2Identity(
  runtimeId: 'a' * 64,
  instanceId: 'b' * 64,
  journalId: 'c' * 64,
  port: 8788,
);
final scope = RemoteScope.fromJson({
  'endpoint': 'https://127.0.0.1:8799',
  'tlsFingerprint': 'd' * 64,
  'runtimeId': identity.runtimeId,
  'journalId': identity.journalId,
}, allowTestLoopback: true);

class FakeApi extends AxisApi {
  FakeApi() : super('http://127.0.0.1:8788', renewalFixtureEnabled: true);
  final calls = <RemoteAdminV2Consent>[];
  bool fail = false, held = false;
  String grantState = 'not_granted';
  @override
  Future<T> remoteRenewalFixture<T>(RemoteAdminV2Consent consent) async {
    calls.add(consent);
    if (fail) {
      throw const AxisApiError(503, 'remote_outcome_unknown', 'fixture');
    }
    if (consent.action == 'status') {
      return RemoteRenewalFixtureStatus.parse({
        'status': {
          'state': 'active',
          'interfaceName': 'lo0',
          'address': '127.0.0.1',
          'port': 8799,
          'pairingVersion': 2,
          'renewalFixture': true,
          'scope': scope.toJson(),
        },
      }, identity) as T;
    }
    if (consent.action == 'renewal-devices-v1') {
      return RemoteRenewalDevice.parseList({
        'v': 1,
        'devices': [
          {
            'actor': actor,
            'name': 'iPhone 验收设备',
            'keyFingerprint': 'e' * 64,
            'generation': 1,
            'credentialIssuedAt': now,
            'expiresAt': now + 86400000,
            'grantState': grantState,
            'grantEpoch': grantState == 'not_granted' ? null : 1,
            'grantExpiresAt': grantState == 'not_granted'
                ? null
                : now + 30 * 86400000,
          },
        ],
      }) as T;
    }
    if (consent.action == 'grant-renewal-v1') {
      grantState = 'active';
      return RemoteRenewalGrant.parse({
        'grant': {
          'v': 1,
          'actor': actor,
          'grantEpoch': 1,
          'expiresAt': consent.params['expiresAt'],
        },
      }, consent) as T;
    }
    if (consent.action == 'disable-renewal-v1') {
      grantState = 'disabled';
      return RemoteRenewalGrant.parse({
        'grant': {'v': 1, 'actor': actor, 'grantEpoch': 1, 'disabled': true},
      }, consent) as T;
    }
    throw StateError('unexpected fixture action');
  }
}

Future<void> open(
  WidgetTester t,
  FakeApi api, {
  bool Function()? current,
}) async {
  await t.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showRemoteDevicesDialog(
              context: context,
              api: api,
              english: false,
              isCurrent: current,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pumpAndSettle();
}

void main() {
  testWidgets(
    'explicit fixture screen reads only on entry; exact grant requires confirmation and no duplicate initial invitation',
    (t) async {
      final api = FakeApi();
      addTearDown(api.close);
      await open(t, api);
      expect(find.text('设备续期 · 隔离验收'), findsOneWidget);
      expect(find.text('iPhone 验收设备'), findsOneWidget);
      expect(find.byKey(const ValueKey('renewal-invite')), findsNothing);
      expect(api.calls.map((c) => c.action), ['status', 'renewal-devices-v1']);
      final grant = find.byKey(const ValueKey('renewal-grant-$actor'));
      await t.ensureVisible(grant);
      await t.tap(grant);
      await t.pumpAndSettle();
      expect(find.textContaining('设备密钥指纹'), findsOneWidget);
      expect(api.calls.length, 2);
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
      expect(api.calls.length, 2);
      await t.tap(grant);
      await t.pumpAndSettle();
      await t.tap(find.text('确认'));
      await t.pumpAndSettle();
      final c = api.calls.firstWhere((c) => c.action == 'grant-renewal-v1');
      expect(c.params['actor'], actor);
      expect(c.params['keyFingerprint'], 'e' * 64);
      expect(c.params['scope'], scope.toJson());
      expect(c.params['confirm'], true);
      expect(find.textContaining('续期已授权'), findsOneWidget);
      expect(api.calls.where((c) => c.action == 'grant-renewal-v1').length, 1);
      final disable = find.byKey(const ValueKey('renewal-disable-$actor'));
      await t.ensureVisible(disable);
      await t.tap(disable);
      await t.pumpAndSettle();
      await t.tap(find.text('确认'));
      await t.pumpAndSettle();
      expect(
        api.calls
            .firstWhere((c) => c.action == 'disable-renewal-v1')
            .params['grantEpoch'],
        1,
      );
      expect(find.textContaining('续期已停用'), findsOneWidget);
    },
  );
  testWidgets('unverified host fails closed; no mutation or fallback', (
    t,
  ) async {
    final api = FakeApi()..fail = true;
    addTearDown(api.close);
    await open(t, api);
    expect(find.textContaining('无法核验当前授权'), findsOneWidget);
    expect(find.byKey(const ValueKey('renewal-start')), findsNothing);
    expect(api.calls.map((c) => c.action), ['status']);
  });
  testWidgets('invalidated UI after confirmation cannot dispatch grant', (
    t,
  ) async {
    final api = FakeApi();
    addTearDown(api.close);
    bool current = true;
    await open(t, api, current: () => current);
    final button = find.byKey(const ValueKey('renewal-grant-$actor'));
    await t.ensureVisible(button);
    await t.tap(button);
    await t.pumpAndSettle();
    current = false;
    await t.tap(find.text('确认'));
    await t.pumpAndSettle();
    expect(api.calls.map((c) => c.action), ['status', 'renewal-devices-v1']);
  });
}
