import 'dart:async';
import 'dart:convert';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/remote_devices_dialog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _actor = 'remote-01234567-89ab-4cde-8fab-0123456789ab';
final _syntheticCode = 'A' * 43;

class _FakeRemoteApi extends AxisApi {
  _FakeRemoteApi() : super('http://127.0.0.1:8788');
  bool available = true,
      active = false,
      revoked = false,
      wrongInvitation = false;
  int now = 1800000000000;
  int statuses = 0,
      interfaces = 0,
      deviceReads = 0,
      starts = 0,
      stops = 0,
      invites = 0,
      revokes = 0;
  Json? startedBinding;
  Object? statusError;
  Completer<Json>? pendingStart;
  @override
  bool get remoteAvailable => available;
  Json get scope => {
    'endpoint': 'https://192.168.2.8:8789',
    'tlsFingerprint': 'a' * 64,
    'runtimeId': 'b' * 64,
    'journalId': 'c' * 64,
  };
  Json get status => active
      ? {
          'state': 'active',
          'interfaceName': 'en0',
          'address': '192.168.2.8',
          'port': 8789,
          'scope': scope,
        }
      : {'state': 'closed', 'reason': 'not_started'};
  Json get device => {
    'id': _actor,
    'name': '测试手机 / Test phone',
    'role': 'approver',
    'createdAt': 1799999999000,
    'expiresAt': 1800086399000,
    'revokedAt': revoked ? now : null,
  };

  @override
  Future<Json> remoteStatus() async {
    statuses++;
    if (statusError != null) throw statusError!;
    return status;
  }

  @override
  Future<List<Json>> remoteInterfaces() async {
    interfaces++;
    return [
      {'interfaceName': 'en0', 'address': '192.168.2.8'},
    ];
  }

  @override
  Future<List<Json>> remoteDevices() async {
    deviceReads++;
    return [device];
  }

  @override
  Future<Json> remoteStart({
    required String interfaceName,
    required String address,
    required int port,
    required bool confirm,
  }) async {
    starts++;
    startedBinding = {
      'interfaceName': interfaceName,
      'address': address,
      'port': port,
      'confirm': confirm,
    };
    if (pendingStart != null) return pendingStart!.future;
    active = true;
    return status;
  }

  @override
  Future<Json> remoteStop({required bool confirm}) async {
    expect(confirm, isTrue);
    stops++;
    active = false;
    return status;
  }

  @override
  Future<Json> remoteInvite({required bool confirm}) async {
    expect(confirm, isTrue);
    invites++;
    return {
      'v': 1,
      ...scope,
      if (wrongInvitation) 'endpoint': 'https://192.168.2.9:8789',
      'code': _syntheticCode,
      'expiresAt': now + 300000,
    };
  }

  @override
  Future<Json> remoteRevoke({
    required String deviceId,
    required bool confirm,
  }) async {
    expect(deviceId, _actor);
    expect(confirm, isTrue);
    revokes++;
    revoked = true;
    return device;
  }
}

Finder _key(String value) => find.byKey(ValueKey(value));

Future<void> _open(
  WidgetTester tester,
  _FakeRemoteApi api, {
  bool english = false,
  Size size = const Size(1100, 800),
  bool Function()? isCurrent,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: AxisTheme.create(english ? Brightness.light : Brightness.dark),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => AxisRemoteDevicesDialog(
                api: api,
                english: english,
                nowMillis: () => api.now,
                isCurrent: isCurrent,
              ),
            ),
            child: const Text('Open device control'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open device control'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String key) async {
  final finder = _key(key);
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _selectAndPort(WidgetTester tester) async {
  await _tap(tester, 'remote-interface');
  await tester.tap(find.text('en0 · 192.168.2.8').last);
  await tester.pumpAndSettle();
  await tester.enterText(_key('remote-port'), '8789');
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'closed defaults require exact selected interface and port plus explicit confirmation',
    (tester) async {
      final api = _FakeRemoteApi();
      await _open(tester, api);
      expect(find.text('已关闭'), findsOneWidget);
      expect(api.statuses, 1);
      expect(api.interfaces, 1);
      expect(api.deviceReads, 1);
      expect(api.starts, 0);
      expect(
        tester.widget<TextField>(_key('remote-port')).controller?.text,
        '8799',
      );
      expect(
        tester.widget<FilledButton>(_key('remote-start')).onPressed,
        isNull,
      );
      await _selectAndPort(tester);
      expect(
        tester.widget<FilledButton>(_key('remote-start')).onPressed,
        isNotNull,
      );
      await _tap(tester, 'remote-start');
      expect(find.text('开启手机连接？'), findsOneWidget);
      expect(find.textContaining('192.168.2.8:8789'), findsOneWidget);
      expect(api.starts, 0);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(api.starts, 0);
      await _tap(tester, 'remote-start');
      await _tap(tester, 'remote-confirm');
      expect(api.starts, 1);
      expect(api.startedBinding, {
        'interfaceName': 'en0',
        'address': '192.168.2.8',
        'port': 8789,
        'confirm': true,
      });
      expect(find.text('已开启'), findsOneWidget);
      expect(api.invites, 0);
      await _tap(tester, 'remote-done');
      expect(
        api.stops,
        0,
        reason: 'closing dialog does not stop host/listener',
      );
    },
  );

  testWidgets(
    'invitation hidden, clipboard explicit and exact scoped; expiry and wrong scope deny copy',
    (tester) async {
      final api = _FakeRemoteApi()..active = true;
      final copied = <String>[];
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
      await _open(tester, api);
      expect(api.invites, 0);
      expect(_key('remote-copy'), findsNothing);
      await _tap(tester, 'remote-invite');
      expect(api.invites, 1);
      expect(find.textContaining(_syntheticCode), findsNothing);
      expect(find.textContaining('已隐藏'), findsOneWidget);
      expect(copied, isEmpty);
      final statusReads = api.statuses;
      await _tap(tester, 'remote-copy');
      expect(api.statuses, statusReads + 1, reason: 'fresh scope before copy');
      expect(copied.length, 1);
      expect(jsonDecode(copied.single), {
        'v': 1,
        ...api.scope,
        'code': _syntheticCode,
        'expiresAt': api.now + 300000,
      });
      api.now += 300000;
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(_key('remote-copy'), findsNothing);
      api.wrongInvitation = true;
      await _tap(tester, 'remote-invite');
      expect(api.invites, 2);
      expect(find.textContaining('结果未确认'), findsOneWidget);
      expect(_key('remote-copy'), findsNothing);
      expect(copied.length, 1);
      expect(find.textContaining(_syntheticCode), findsNothing);
      await _tap(tester, 'remote-refresh');
      expect(api.invites, 2, reason: 'refresh must not generate automatically');
      api.wrongInvitation = false;
      await _tap(tester, 'remote-invite');
      expect(_key('remote-copy'), findsOneWidget);
      api.active = false; // listener stopped elsewhere before explicit copy
      await _tap(tester, 'remote-copy');
      expect(copied.length, 1);
      expect(_key('remote-copy'), findsNothing);
      expect(find.textContaining('请刷新后再决定'), findsOneWidget);
      await _tap(tester, 'remote-refresh');
      expect(find.text('已关闭'), findsOneWidget);
      await _tap(tester, 'remote-done');
    },
  );

  testWidgets(
    'stop and revoke explicitly confirmed; closing/expiry clears copy; no hidden actions',
    (tester) async {
      final api = _FakeRemoteApi()..active = true;
      await _open(tester, api);
      await _tap(tester, 'remote-invite');
      expect(_key('remote-copy'), findsOneWidget);
      await _tap(tester, 'remote-revoke-$_actor');
      expect(find.text('撤销此设备？'), findsOneWidget);
      expect(api.revokes, 0);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(api.revokes, 0);
      await _tap(tester, 'remote-revoke-$_actor');
      await _tap(tester, 'remote-confirm');
      expect(api.revokes, 1);
      expect(find.textContaining('已撤销'), findsOneWidget);
      expect(_key('remote-copy'), findsNothing);
      await _tap(tester, 'remote-invite');
      await _tap(tester, 'remote-stop');
      expect(find.text('停止手机连接？'), findsOneWidget);
      expect(api.stops, 0);
      await _tap(tester, 'remote-confirm');
      expect(api.stops, 1);
      expect(find.text('已关闭'), findsOneWidget);
      expect(_key('remote-copy'), findsNothing);
      expect(_key('remote-invite'), findsNothing);
      await _tap(tester, 'remote-done');
    },
  );

  testWidgets(
    'unknown mutation requires refresh; busy dismiss guarded; host disposal suppresses late result',
    (tester) async {
      final api = _FakeRemoteApi();
      await _open(tester, api);
      await _selectAndPort(tester);
      final pending = Completer<Json>();
      api.pendingStart = pending;
      await _tap(tester, 'remote-start');
      await tester.tap(_key('remote-confirm'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(api.starts, 1);
      pending.completeError(StateError('secret must not be rendered'));
      await tester.pumpAndSettle();
      expect(find.textContaining('结果未确认'), findsOneWidget);
      expect(find.textContaining('secret must not be rendered'), findsNothing);
      expect(api.starts, 1);
      await _tap(tester, 'remote-refresh');
      expect(api.starts, 1);
      final late = Completer<Json>();
      api.pendingStart = late;
      await _tap(tester, 'remote-start');
      await tester.tap(_key('remote-confirm'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(api.starts, 2);
      expect(
        tester.widget<FilledButton>(_key('remote-done')).onPressed,
        isNull,
      );
      await tester.tap(_key('remote-done'));
      await tester.tapAt(const Offset(5, 5)); // outside the dialog barrier
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_key('remote-devices-dialog'), findsOneWidget);
      expect(find.textContaining('请求处理中'), findsOneWidget);
      // Host/session UI disposal may still remove a route; do not update a
      // disposed state when the already-sent request eventually resolves.
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      api.active = true;
      late.complete(api.status);
      await tester.pumpAndSettle();
      expect(api.starts, 2);
      expect(api.invites, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'invalidated session cannot submit confirmation; narrow English dialog fits',
    (tester) async {
      final api = _FakeRemoteApi();
      var current = true;
      await _open(
        tester,
        api,
        english: true,
        size: const Size(390, 620),
        isCurrent: () => current,
      );
      expect(find.text('Phone connection'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _selectAndPort(tester);
      await _tap(tester, 'remote-start');
      expect(find.text('Enable phone connection?'), findsOneWidget);
      current = false;
      await _tap(tester, 'remote-confirm');
      expect(api.starts, 0);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.textContaining('Host connection changed'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _tap(tester, 'remote-done');
    },
  );
  testWidgets(
    'known old host shows update and reconnect guidance, never raw host error',
    (tester) async {
      final api = _FakeRemoteApi()
        ..statusError = const AxisApiError(
          404,
          'remote_unsupported',
          'untrusted host details',
        );
      await _open(tester, api);
      expect(find.textContaining('请更新并重新连接本机主机'), findsOneWidget);
      expect(find.textContaining('untrusted host details'), findsNothing);
      expect(_key('remote-start'), findsNothing);
      expect(api.starts, 0);
      expect(api.invites, 0);
      await _tap(tester, 'remote-done');
    },
  );
}
