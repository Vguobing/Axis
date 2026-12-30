import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/remote_devices_dialog.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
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
  List<Json>? records;
  final revokedIds = <String>[];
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
    return records ?? [device];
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
    expect(confirm, isTrue);
    revokes++;
    revokedIds.add(deviceId);
    if (records != null) {
      final index = records!.indexWhere((row) => row['id'] == deviceId);
      expect(index, isNonNegative);
      final updated = {...records![index], 'revokedAt': now};
      records![index] = updated;
      return updated;
    }
    expect(deviceId, _actor);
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
  GlobalKey? captureKey,
  ThemeData? qaTheme,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    RepaintBoundary(
      key: captureKey,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme:
            qaTheme ??
            AxisTheme.create(english ? Brightness.light : Brightness.dark),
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
    ),
  );
  await tester.tap(find.text('Open device control'));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String key) async {
  if (key == 'remote-invite' && _key(key).evaluate().isEmpty) {
    await _tap(tester, 'remote-choose-new');
  }
  if (key.startsWith('remote-revoke-') && _key(key).evaluate().isEmpty) {
    await _tap(tester, 'remote-choose-existing');
  }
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

// White, 64×64 synthetic placeholder PNG. Widget tests verify presentation,
// not barcode rendering. The isolated native Vision test checks QR contents.
final _testQrPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAAAAACPAi4CAAAAKUlEQVR4nO3MQREAAAwCIPuX1hD77SAA6VEEAoFAIBAIBAKBQCAQfA8Gpwvw4pr3blgAAAAASUVORK5CYII=',
);
const _qrChannel = MethodChannel('axis/remote-qr-render');

void _macQrFixture() {
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
  addTearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_qrChannel, null);
  });
}

Future<void> _revealQr(WidgetTester tester) async {
  final finder = _key('remote-show-qr');
  await tester.ensureVisible(finder);
  // The actual image codec is an engine asynchronous operation; keep this
  // local synthetic fixture decode out of the fake clock.
  await tester.runAsync(() async {
    await tester.tap(finder);
    await Future<void>.delayed(const Duration(milliseconds: 150));
  });
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'existing records default; changing journeys does not read, issue, revoke or start; QR is hidden on exit',
    (tester) async {
      _macQrFixture();
      final api = _FakeRemoteApi()..active = true;
      var renders = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_qrChannel, (_) async {
            renders++;
            return _testQrPng;
          });
      await _open(tester, api);
      final reads = api.statuses, deviceReads = api.deviceReads;
      expect(_key('remote-record-$_actor'), findsOneWidget);
      expect(_key('remote-invite'), findsNothing);
      expect(api.invites, 0);
      await _tap(tester, 'remote-choose-new');
      expect(_key('remote-record-$_actor'), findsNothing);
      expect(_key('remote-invite'), findsOneWidget);
      expect(api.statuses, reads);
      expect(api.deviceReads, deviceReads);
      expect(api.invites, 0);
      await _tap(tester, 'remote-invite');
      await _revealQr(tester);
      expect(_key('remote-qr-image'), findsOneWidget);
      expect(renders, 1);
      final revealedReads = api.statuses;
      await _tap(tester, 'remote-choose-existing');
      expect(_key('remote-qr-image'), findsNothing);
      expect(_key('remote-record-$_actor'), findsOneWidget);
      await _tap(tester, 'remote-choose-new');
      expect(_key('remote-qr-image'), findsNothing);
      expect(_key('remote-show-qr'), findsOneWidget);
      expect(_key('remote-copy'), findsOneWidget);
      expect(renders, 1);
      expect(api.statuses, revealedReads);
      expect(api.deviceReads, deviceReads);
      expect(api.invites, 1);
      expect(api.starts + api.stops + api.revokes, 0);
      await _tap(tester, 'remote-done');
    },
  );

  testWidgets(
    'empty records lead to explicit add route; closed/unknown service never offers invitation',
    (tester) async {
      final api = _FakeRemoteApi()..records = [];
      await _open(tester, api, size: const Size(320, 600), english: true);
      final reads = api.statuses;
      expect(find.text('No remote authorization records yet.'), findsOneWidget);
      expect(_key('remote-invite'), findsNothing);
      await _tap(tester, 'remote-empty-add-device');
      expect(_key('remote-invite'), findsNothing);
      expect(find.textContaining('enable the service above'), findsOneWidget);
      expect(api.statuses, reads);
      expect(api.starts + api.invites + api.revokes, 0);
      api.statusError = StateError('synthetic unavailable');
      await _tap(tester, 'remote-refresh');
      expect(_key('remote-invite'), findsNothing);
      expect(find.textContaining('on and verified'), findsOneWidget);
      expect(find.textContaining('synthetic unavailable'), findsNothing);
      expect(tester.takeException(), isNull);
      await _tap(tester, 'remote-done');
    },
  );

  testWidgets(
    'port field keeps same element, controller and focus across width change',
    (tester) async {
      final api = _FakeRemoteApi();
      await _open(tester, api, english: true, size: const Size(1100, 800));
      await _selectAndPort(tester);
      final port = _key('remote-port');
      final before = tester.element(port);
      final controller = tester.widget<TextField>(port).controller!;
      final focus = tester.widget<TextField>(port).focusNode!;
      await tester.tap(port);
      await tester.pumpAndSettle();
      expect(focus.hasFocus, true);
      final reads = api.statuses;
      tester.view.physicalSize = const Size(320, 600);
      await tester.pumpAndSettle();
      expect(tester.element(port), same(before));
      expect(tester.widget<TextField>(port).controller, same(controller));
      expect(tester.widget<TextField>(port).focusNode, same(focus));
      expect(controller.text, '8789');
      expect(focus.hasFocus, true);
      expect(api.statuses, reads);
      expect(api.starts + api.invites + api.revokes, 0);
      tester.view.physicalSize = const Size(1100, 800);
      await tester.pumpAndSettle();
      expect(tester.element(port), same(before));
      expect(controller.text, '8789');
      expect(focus.hasFocus, true);
      expect(tester.takeException(), isNull);
      await _tap(tester, 'remote-done');
    },
  );

  final visualDir = Platform.environment['AXIS_QA_PAIRING_QR_DIR'];
  if (visualDir != null) {
    for (final english in [false, true]) {
      testWidgets('synthetic QR visual fixture $english', (tester) async {
        _macQrFixture();
        final key = GlobalKey();
        var theme = AxisTheme.create(
          english ? Brightness.light : Brightness.dark,
        );
        final bytes = await tester.runAsync(() async {
          final fixture = File('$visualDir/expired-fixture.png');
          final fontFile = File('/System/Library/Fonts/STHeiti Medium.ttc');
          if (fontFile.existsSync()) {
            final font = FontLoader('AxisPairingQA')
              ..addFont(fontFile.readAsBytes().then(ByteData.sublistView));
            await font.load();
            theme = theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: 'AxisPairingQA'),
              primaryTextTheme: theme.primaryTextTheme.apply(
                fontFamily: 'AxisPairingQA',
              ),
            );
          }
          final icons = File(
            'build/macos/Build/Products/Debug/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
          );
          if (icons.existsSync()) {
            final font = FontLoader('MaterialIcons')
              ..addFont(icons.readAsBytes().then(ByteData.sublistView));
            await font.load();
          }
          return fixture.readAsBytes();
        });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(_qrChannel, (_) async => bytes!);
        await _open(
          tester,
          _FakeRemoteApi()..active = true,
          english: english,
          size: english ? const Size(390, 560) : const Size(1000, 800),
          captureKey: key,
          qaTheme: theme,
        );
        await _tap(tester, 'remote-invite');
        await _revealQr(tester);
        await tester.ensureVisible(_key('remote-qr-image'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            await File(
              '$visualDir/qr-${english ? 'light-narrow' : 'dark-wide'}.png',
            ).writeAsBytes(png!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
        await _tap(tester, 'remote-done');
      });
    }
  }

  // Opt-in screenshots contain only synthetic authorization rows and never
  // generate or reveal an invitation. The usual widget suite remains hermetic.
  final recordsVisualDir = Platform.environment['AXIS_QA_DEVICE_RECORDS_DIR'];
  if (recordsVisualDir != null) {
    for (final english in [false, true]) {
      testWidgets('synthetic authorization visual fixture $english', (
        tester,
      ) async {
        final key = GlobalKey();
        final api = _FakeRemoteApi()..active = true;
        api.records = [
          {...api.device, 'name': 'iPhone 15 Pro Max'},
          {
            ...api.device,
            'id': 'remote-11234567-89ab-4cde-8fab-0123456789ac',
            'name': 'iPhone 15 Pro Max',
            'createdAt': api.now - 86500000,
            'expiresAt': api.now - 100000,
          },
          {
            ...api.device,
            'id': 'remote-21234567-89ab-4cde-8fab-0123456789ad',
            'name': 'iPhone 15 Pro Max',
            'revokedAt': api.now,
          },
        ];
        var theme = AxisTheme.create(
          english ? Brightness.light : Brightness.dark,
        );
        await tester.runAsync(() async {
          final font = File('/System/Library/Fonts/STHeiti Medium.ttc');
          if (font.existsSync()) {
            await (FontLoader(
              'AxisRecordsQA',
            )..addFont(font.readAsBytes().then(ByteData.sublistView))).load();
            theme = theme.copyWith(
              textTheme: theme.textTheme.apply(fontFamily: 'AxisRecordsQA'),
              primaryTextTheme: theme.primaryTextTheme.apply(
                fontFamily: 'AxisRecordsQA',
              ),
            );
          }
          final icons = File(
            'build/macos/Build/Products/Debug/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
          );
          if (icons.existsSync()) {
            await (FontLoader(
              'MaterialIcons',
            )..addFont(icons.readAsBytes().then(ByteData.sublistView))).load();
          }
        });
        await _open(
          tester,
          api,
          english: english,
          size: english ? const Size(390, 680) : const Size(1000, 800),
          captureKey: key,
          qaTheme: theme,
        );
        await tester.ensureVisible(
          _key(
            'remote-record-status-remote-21234567-89ab-4cde-8fab-0123456789ad',
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(api.invites, 0);
        expect(api.revokes, 0);
        await tester.runAsync(() async {
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = await boundary.toImage(pixelRatio: 1);
          try {
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            await File(
              '$recordsVisualDir/records-${english ? 'light-narrow' : 'dark-wide'}.png',
            ).writeAsBytes(png!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        });
        await _tap(tester, 'remote-done');
      });
    }
  }

  testWidgets(
    'QR only explicitly revealed, exact full JSON and status, hide/refresh/expiry',
    (tester) async {
      _macQrFixture();
      final api = _FakeRemoteApi()..active = true;
      final payloads = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_qrChannel, (call) async {
            expect(call.method, 'render');
            payloads.add(call.arguments as String);
            return _testQrPng;
          });
      await _open(tester, api);
      expect(_key('remote-show-qr'), findsNothing);
      await _tap(tester, 'remote-invite');
      expect(_key('remote-show-qr'), findsOneWidget);
      expect(_key('remote-qr-image'), findsNothing);
      expect(payloads, isEmpty);
      final reads = api.statuses;
      await _revealQr(tester);
      expect(
        api.statuses,
        reads + 1,
        reason: 'verify current scope before revealing',
      );
      expect(
        payloads.single,
        jsonEncode({
          'v': 1,
          ...api.scope,
          'code': _syntheticCode,
          'expiresAt': api.now + 300000,
        }),
      );
      expect(api.invites, 1, reason: 'reveal does not issue an invitation');
      expect(_key('remote-qr-image'), findsOneWidget);
      expect(find.textContaining(_syntheticCode), findsNothing);
      expect(find.textContaining('请勿截图'), findsOneWidget);
      await _tap(tester, 'remote-hide-qr');
      expect(_key('remote-qr-image'), findsNothing);
      expect(_key('remote-show-qr'), findsOneWidget);
      await _revealQr(tester);
      expect(_key('remote-qr-image'), findsOneWidget);
      await _tap(tester, 'remote-refresh');
      expect(_key('remote-qr-image'), findsNothing);
      expect(_key('remote-copy'), findsOneWidget);
      await _revealQr(tester);
      expect(_key('remote-qr-image'), findsOneWidget);
      api.now += 300000;
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(_key('remote-qr-image'), findsNothing);
      expect(_key('remote-show-qr'), findsNothing);
      expect(_key('remote-copy'), findsNothing);
      expect(api.invites, 1);
      await _tap(tester, 'remote-done');
    },
  );

  testWidgets(
    'QR failed rendering keeps copy fallback, scope mismatch blocks rendering',
    (tester) async {
      _macQrFixture();
      final api = _FakeRemoteApi()..active = true;
      var renders = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_qrChannel, (call) async {
            renders++;
            throw PlatformException(
              code: 'qr_unavailable',
              details: _syntheticCode,
            );
          });
      await _open(tester, api, english: true);
      await _tap(tester, 'remote-invite');
      await _tap(tester, 'remote-show-qr');
      expect(renders, 1);
      expect(find.textContaining('QR code unavailable'), findsOneWidget);
      expect(_key('remote-copy'), findsOneWidget);
      expect(_key('remote-qr-image'), findsNothing);
      expect(find.textContaining(_syntheticCode), findsNothing);
      api.active = false;
      await _tap(tester, 'remote-show-qr');
      expect(renders, 1);
      expect(_key('remote-copy'), findsNothing);
      expect(_key('remote-qr-image'), findsNothing);
      await _tap(tester, 'remote-done');
    },
  );

  testWidgets(
    'visible QR hides on loss of active scope, inactivity and close',
    (tester) async {
      _macQrFixture();
      final api = _FakeRemoteApi()..active = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_qrChannel, (_) async => _testQrPng);
      await _open(tester, api, size: const Size(390, 500));
      await _tap(tester, 'remote-invite');
      await _revealQr(tester);
      expect(_key('remote-qr-image'), findsOneWidget);
      expect(tester.takeException(), isNull);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pumpAndSettle();
      expect(_key('remote-qr-image'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(
        _key('remote-qr-image'),
        findsNothing,
        reason: 'no auto reveal on resume',
      );
      await _revealQr(tester);
      expect(_key('remote-qr-image'), findsOneWidget);
      final reads = api.statuses;
      api.active = false;
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(api.statuses, greaterThan(reads));
      expect(_key('remote-qr-image'), findsNothing);
      expect(_key('remote-copy'), findsNothing);
      api.active = true;
      await _tap(tester, 'remote-refresh');
      await _tap(tester, 'remote-invite');
      await _revealQr(tester);
      expect(_key('remote-qr-image'), findsOneWidget);
      await _tap(tester, 'remote-done');
      expect(_key('remote-qr-image'), findsNothing);
      await tester.tap(find.text('Open device control'));
      await tester.pumpAndSettle();
      expect(_key('remote-qr-image'), findsNothing);
      expect(
        _key('remote-copy'),
        findsNothing,
        reason: 'code not retained between dialogs',
      );
      await _tap(tester, 'remote-done');
    },
  );

  testWidgets(
    'new invitation, stop confirmation and cancel all hide prior QR',
    (tester) async {
      _macQrFixture();
      final api = _FakeRemoteApi()..active = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_qrChannel, (_) async => _testQrPng);
      await _open(tester, api);
      await _tap(tester, 'remote-invite');
      await _revealQr(tester);
      expect(_key('remote-qr-image'), findsOneWidget);
      await _tap(tester, 'remote-invite');
      expect(api.invites, 2);
      expect(_key('remote-qr-image'), findsNothing);
      await _revealQr(tester);
      await _tap(tester, 'remote-stop');
      expect(_key('remote-qr-image'), findsNothing);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(_key('remote-qr-image'), findsNothing);
      expect(api.stops, 0);
      await _revealQr(tester);
      await _tap(tester, 'remote-stop');
      await _tap(tester, 'remote-confirm');
      expect(api.stops, 1);
      expect(_key('remote-qr-image'), findsNothing);
      expect(_key('remote-show-qr'), findsNothing);
      await _tap(tester, 'remote-done');
    },
  );

  testWidgets('late native QR after inactive/resume cannot reveal old image', (
    tester,
  ) async {
    _macQrFixture();
    final api = _FakeRemoteApi()..active = true;
    final pending = Completer<Uint8List>();
    var renders = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_qrChannel, (_) {
          renders++;
          return pending.future;
        });
    await _open(tester, api);
    await _tap(tester, 'remote-invite');
    await tester.ensureVisible(_key('remote-show-qr'));
    await tester.tap(_key('remote-show-qr'));
    await tester.pump();
    expect(renders, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.runAsync(() async {
      pending.complete(_testQrPng);
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();
    expect(_key('remote-qr-image'), findsNothing);
    expect(_key('remote-copy'), findsOneWidget);
    await _tap(tester, 'remote-done');
  });

  testWidgets(
    'closed defaults require exact selected interface and port plus explicit confirmation',
    (tester) async {
      final api = _FakeRemoteApi();
      await _open(tester, api);
      expect(find.text('连接服务已关闭'), findsOneWidget);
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
      expect(find.text('连接服务已开启'), findsOneWidget);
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
      expect(find.text('连接服务已关闭'), findsOneWidget);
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
      expect(find.text('撤销此授权？'), findsOneWidget);
      expect(api.revokes, 0);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(api.revokes, 0);
      await _tap(tester, 'remote-revoke-$_actor');
      await _tap(tester, 'remote-confirm');
      expect(api.revokes, 1);
      expect(find.text('已撤销 1'), findsOneWidget);
      expect(find.text('已撤销'), findsOneWidget);
      expect(_key('remote-copy'), findsNothing);
      await _tap(tester, 'remote-invite');
      await _tap(tester, 'remote-stop');
      expect(find.text('停止手机连接？'), findsOneWidget);
      expect(api.stops, 0);
      await _tap(tester, 'remote-confirm');
      expect(api.stops, 1);
      expect(find.text('连接服务已关闭'), findsOneWidget);
      expect(_key('remote-copy'), findsNothing);
      expect(_key('remote-invite'), findsNothing);
      await _tap(tester, 'remote-done');
    },
  );

  testWidgets(
    'same display names remain distinct, truthful records; revoke exact selected ID only',
    (tester) async {
      const second = 'remote-11234567-89ab-4cde-8fab-0123456789ab';
      const third = 'remote-21234567-89ab-4cde-8fab-0123456789ac';
      final api = _FakeRemoteApi()..active = true;
      api.records = [
        {...api.device, 'name': 'iPhone 15 Pro Max'},
        {...api.device, 'id': second, 'name': 'iPhone 15 Pro Max'},
        {
          ...api.device,
          'id': third,
          'name': 'iPhone 15 Pro Max',
          'createdAt': api.now - 86400000,
          'expiresAt': api.now,
        },
      ];
      await _open(tester, api, size: const Size(390, 560));
      expect(find.text('手机授权记录'), findsOneWidget);
      expect(find.text('共 3 条记录'), findsOneWidget);
      expect(find.text('未过期 2'), findsOneWidget);
      expect(find.text('已过期 1'), findsOneWidget);
      expect(find.text('已撤销 0'), findsOneWidget);
      expect(find.textContaining('记录数不等于手机数量'), findsOneWidget);
      expect(find.textContaining('原授权重连'), findsOneWidget);
      expect(find.text('iPhone 15 Pro Max'), findsNWidgets(3));
      expect(find.text('记录 …6789ab · 第 1 条'), findsOneWidget);
      expect(find.text('记录 …6789ab · 第 2 条'), findsOneWidget);
      expect(find.textContaining('有记录尾号相同'), findsOneWidget);
      expect(
        find.textContaining(_actor),
        findsNothing,
        reason: 'full IDs stay hidden until explicit confirmation',
      );
      expect(find.textContaining(second), findsNothing);
      expect(api.invites, 0);
      expect(api.revokes, 0);
      await _tap(tester, 'remote-revoke-$second');
      expect(find.text('撤销此授权？'), findsOneWidget);
      expect(find.textContaining('记录：$second'), findsOneWidget);
      expect(find.textContaining('记录：$_actor'), findsNothing);
      expect(api.revokes, 0);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(api.revokes, 0);
      await _tap(tester, 'remote-revoke-$second');
      await _tap(tester, 'remote-confirm');
      expect(api.revokedIds, [second]);
      expect(find.text('共 3 条记录'), findsOneWidget);
      expect(find.text('未过期 1'), findsOneWidget);
      expect(find.text('已过期 1'), findsOneWidget);
      expect(find.text('已撤销 1'), findsOneWidget);
      expect(
        tester.widget<Text>(_key('remote-record-status-$_actor')).data,
        '未过期',
      );
      expect(
        tester.widget<Text>(_key('remote-record-status-$second')).data,
        '已撤销',
      );
      expect(
        tester.widget<Text>(_key('remote-record-status-$third')).data,
        '已过期',
      );
      expect(_key('remote-revoke-$second'), findsNothing);
      expect(api.invites, 0);
      expect(tester.takeException(), isNull);
      await _tap(tester, 'remote-done');
    },
  );

  testWidgets(
    'narrow dialog wraps the complete model and expires a record without polling',
    (tester) async {
      final api = _FakeRemoteApi()..active = true;
      final name = 'iPhone 15 Pro Max · ${'W' * 40}';
      api.records = [
        {
          ...api.device,
          'name': name,
          'createdAt': api.now - 86399000,
          'expiresAt': api.now + 1000,
        },
      ];
      await _open(tester, api, english: true, size: const Size(320, 500));
      expect(find.text('Phone authorization records'), findsOneWidget);
      expect(find.text('1 record'), findsOneWidget);
      expect(find.text('Unexpired 1'), findsOneWidget);
      final label = _key('remote-record-name-$_actor');
      await tester.ensureVisible(label);
      await tester.pumpAndSettle();
      final widget = tester.widget<Text>(label);
      expect(widget.data, name);
      expect(widget.maxLines, isNull);
      expect(widget.softWrap, isTrue);
      final text = tester.renderObject<RenderParagraph>(label);
      expect(text.didExceedMaxLines, isFalse);
      expect(
        text.size.height,
        greaterThan(30),
        reason: 'full model/name occupies multiple lines at 320px',
      );
      final reads = api.deviceReads, statuses = api.statuses;
      api.now += 1000;
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Unexpired 0'), findsOneWidget);
      expect(find.text('Expired 1'), findsOneWidget);
      expect(
        tester.widget<Text>(_key('remote-record-status-$_actor')).data,
        'Expired',
      );
      expect(api.deviceReads, reads);
      expect(api.statuses, statuses);
      expect(api.invites, 0);
      expect(api.revokes, 0);
      expect(tester.takeException(), isNull);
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
      expect(
        tester.widget<OutlinedButton>(_key('remote-choose-existing')).onPressed,
        isNull,
      );
      expect(
        tester.widget<OutlinedButton>(_key('remote-choose-new')).onPressed,
        isNull,
      );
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
