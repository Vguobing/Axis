import 'dart:async';
import 'dart:convert';

import 'package:axis_client/remote_axis_home.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'remote_session_test.dart' as f;

const _channel = MethodChannel('axis/remote-qr-scan');
final _invite = jsonEncode(f.invitation.toJson());
final _button = find.byKey(const ValueKey('remote-scan-qr'));
final _field = find.byKey(const ValueKey('remote-invitation'));
final _pair = find.byKey(const ValueKey('remote-pair'));

class _Fixture {
  final calls = <MethodCall>[];
  Completer<Object?> scan = Completer<Object?>();
  Completer<Object?>? cancelGate;
  int sessions = 0;
  int now = f.clock;

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) {
      calls.add(call);
      if (call.method == 'cancel') {
        return cancelGate?.future ?? Future<Object?>.value();
      }
      if (call.method == 'scan') return scan.future;
      throw StateError('Unexpected synthetic channel call');
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: RemoteAxisHome(
          english: false,
          pollInterval: Duration.zero,
          now: () => now,
          sessionFactory: (_) {
            sessions++;
            throw StateError('Synthetic session factory');
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapScan(WidgetTester tester) async {
    if (_button.evaluate().isEmpty) {
      final newJourney = find.byKey(const ValueKey('remote-journey-new'));
      await tester.ensureVisible(newJourney);
      await tester.tap(newJourney);
      await tester.pumpAndSettle();
    }
    // The test needs direct inspection of the obscured controller, so opt in
    // to manual entry; selecting the path must not start a camera or pair.
    if (_field.evaluate().isEmpty) {
      final paste = find.byKey(const ValueKey('remote-manual-invitation'));
      await tester.ensureVisible(paste);
      await tester.tap(paste);
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(_button);
    await tester.tap(_button);
    await tester.pump();
  }

  String text(WidgetTester tester) =>
      tester.widget<TextField>(_field).controller!.text;
}

void main() {
  testWidgets(
    'explicit scan only, valid destination displayed without secret, pairing remains explicit',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      expect(fixture.calls, isEmpty);
      expect(fixture.sessions, 0);
      await fixture.tapScan(tester);
      expect(fixture.calls.single.method, 'scan');
      expect(fixture.calls.single.arguments, {'english': false});
      expect(tester.widget<FilledButton>(_button).onPressed, isNull);
      // iOS permission sheet may briefly make the app inactive. This must not
      // cancel the explicit camera request or auto-pair when the sheet closes.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(fixture.calls.length, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      fixture.scan.complete(_invite);
      await tester.pumpAndSettle();
      expect(fixture.sessions, 0);
      expect(fixture.text(tester), _invite);
      expect(tester.widget<TextField>(_field).obscureText, isTrue);
      final endpoint = tester.widget<Text>(
        find.byKey(const ValueKey('remote-scanned-endpoint')),
      );
      expect(endpoint.data, contains(f.invitation.scope.endpoint));
      expect(endpoint.data, isNot(contains(f.invitation.code)));
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Text &&
              (widget.data?.contains(f.invitation.scope.tlsFingerprint) ??
                  false),
        ),
        findsNothing,
      );
      expect(tester.widget<FilledButton>(_pair).onPressed, isNotNull);
      await tester.ensureVisible(_pair);
      await tester.tap(_pair);
      await tester.pumpAndSettle();
      expect(fixture.sessions, 1); // only after explicit pair tap
      expect(fixture.text(tester), isEmpty);
    },
  );

  testWidgets('true background cancels and ignores a late camera reply', (
    tester,
  ) async {
    final fixture = _Fixture();
    await fixture.pump(tester);
    await fixture.tapScan(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(fixture.calls.map((e) => e.method), ['scan', 'cancel']);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    fixture.scan.complete(_invite);
    await tester.pumpAndSettle();
    expect(_field, findsNothing);
    final newJourney = find.byKey(const ValueKey('remote-journey-new'));
    await tester.tap(newJourney);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('remote-manual-invitation')));
    await tester.pumpAndSettle();
    expect(fixture.text(tester), isEmpty);
    expect(fixture.sessions, 0);
    expect(find.byKey(const ValueKey('remote-scanned-endpoint')), findsNothing);
  });

  testWidgets(
    'invalid/expired QR is rejected; camera refusal keeps paste available',
    (tester) async {
      final fixture = _Fixture();
      await fixture.pump(tester);
      await fixture.tapScan(tester);
      fixture.scan.complete('synthetic-not-an-invitation');
      await tester.pumpAndSettle();
      expect(fixture.text(tester), isEmpty);
      expect(fixture.sessions, 0);
      fixture.scan = Completer<Object?>();
      await fixture.tapScan(tester);
      fixture.now = f.invitation.expiresAt;
      fixture.scan.complete(_invite);
      await tester.pumpAndSettle();
      expect(fixture.text(tester), isEmpty);
      fixture.scan = Completer<Object?>();
      await fixture.tapScan(tester);
      fixture.scan.completeError(
        PlatformException(
          code: 'camera_denied',
          message: 'synthetic private detail',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('synthetic private detail'), findsNothing);
      expect(tester.widget<TextField>(_field).enabled, isTrue);
      fixture.now = f.clock;
      await tester.enterText(_field, _invite);
      await tester.pumpAndSettle();
      expect(fixture.sessions, 0);
      expect(tester.widget<FilledButton>(_pair).onPressed, isNotNull);
    },
  );

  testWidgets('native camera failures are visible beside the scan button', (
    tester,
  ) async {
    final fixture = _Fixture();
    await fixture.pump(tester);
    final notice = find.byKey(const ValueKey('remote-scan-notice'));
    for (final entry in {
      'camera_denied': '相机权限未获允许',
      'camera_unavailable': '相机未能启动或被中断',
      'unavailable': '扫码界面暂时无法打开',
      'invalid_qr': '无法识别该二维码',
    }.entries) {
      fixture.scan = Completer<Object?>();
      await fixture.tapScan(tester);
      expect(find.byKey(const ValueKey('remote-scan-opening')), findsOneWidget);
      expect(notice, findsNothing);
      fixture.scan.completeError(
        PlatformException(code: entry.key, message: 'private'),
      );
      await tester.pumpAndSettle();
      expect(notice.hitTestable(), findsOneWidget);
      expect(tester.widget<Text>(notice).data, contains(entry.value));
      expect(find.textContaining('private'), findsNothing);
      expect(tester.widget<FilledButton>(_button).onPressed, isNotNull);
      expect(fixture.sessions, 0);
      expect(fixture.text(tester), isEmpty);
    }
  });

  testWidgets('scanned invitation is erased at expiry, not silently paired', (
    tester,
  ) async {
    final fixture = _Fixture();
    await fixture.pump(tester);
    await fixture.tapScan(tester);
    fixture.scan.complete(_invite);
    await tester.pumpAndSettle();
    expect(fixture.text(tester), _invite);
    final remaining = f.invitation.expiresAt - fixture.now;
    fixture.now = f.invitation.expiresAt;
    await tester.pump(Duration(milliseconds: remaining + 1));
    expect(fixture.text(tester), isEmpty);
    expect(find.byKey(const ValueKey('remote-scanned-endpoint')), findsNothing);
    expect(tester.widget<FilledButton>(_pair).onPressed, isNull);
    expect(fixture.sessions, 0);
  });

  testWidgets('dispose cancels native scan; late result is discarded', (
    tester,
  ) async {
    final fixture = _Fixture();
    await fixture.pump(tester);
    await fixture.tapScan(tester);
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
    expect(fixture.calls.map((e) => e.method), ['scan', 'cancel']);
    fixture.scan.complete(_invite);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(fixture.sessions, 0);
  });

  testWidgets('native cancel timeout cannot lock the login', (tester) async {
    final fixture = _Fixture()..cancelGate = Completer<Object?>();
    await fixture.pump(tester);
    await fixture.tapScan(tester);
    await tester.pump(const Duration(seconds: 96));
    expect(fixture.calls.map((e) => e.method), ['scan', 'cancel']);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(_button).onPressed, isNotNull);
    expect(fixture.sessions, 0);
    fixture.cancelGate!.complete();
    fixture.scan.complete(_invite);
    await tester.pumpAndSettle();
    expect(fixture.text(tester), isEmpty);
  });

  testWidgets('manual paste after scanning cancels the scanned expiry timer', (
    tester,
  ) async {
    final fixture = _Fixture();
    await fixture.pump(tester);
    await fixture.tapScan(tester);
    fixture.scan.complete(_invite);
    await tester.pumpAndSettle();
    await tester.enterText(_field, 'synthetic-new-paste');
    await tester.pumpAndSettle();
    final remaining = f.invitation.expiresAt - fixture.now;
    fixture.now = f.invitation.expiresAt;
    await tester.pump(Duration(milliseconds: remaining + 1));
    expect(fixture.text(tester), 'synthetic-new-paste');
    expect(find.byKey(const ValueKey('remote-scanned-endpoint')), findsNothing);
    expect(fixture.sessions, 0);
  });
}
