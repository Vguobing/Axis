import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:axis_client/native_model_qa.dart';
import 'package:axis_client/native_qa_availability_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('axis/native-model-qa');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final hex = 'a' * 64,
      binding = NativeQABinding(
        host: (
          runtimeId: 'a' * 64,
          instanceId: 'b' * 64,
          port: 23145,
          journalId: 'c' * 64,
        ),
        projectId: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        sessionId: 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
        requestId: 'd' * 64,
        approvalId: 'e' * 64,
        manifestDigest: 'f' * 64,
      );
  Map<String, dynamic> profile() => {
    'state': 'profile',
    'scope': binding.scope,
    'port': binding.host.port,
  };
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  testWidgets(
    'alternate QA entrypoint does nothing until explicit user action, only profile/auth/check/cancel',
    (tester) async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'profile') {
          expect(call.arguments, isNull);
          return profile();
        }
        if (call.method == 'authorizeFixture' ||
            call.method == 'availability') {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          expect(args.keys.toSet(), {'scope', 'port'});
          expect(args['port'], binding.host.port);
          expect(
            Map<String, dynamic>.from(args['scope'] as Map),
            binding.scope,
          );
          return {'state': 'available'};
        }
        expect(call.method, 'cancel');
        return {'state': 'cancelled'};
      });
      await tester.pumpWidget(
        const MaterialApp(home: NativeQAAvailabilityHarness()),
      );
      expect(calls, isEmpty);
      expect(
        tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
        isNull,
      );
      await tester.tap(find.text('选择临时测试令牌（仅本次）'));
      await tester.pumpAndSettle();
      expect(calls, ['profile', 'authorizeFixture']);
      expect(find.text('已验证专用临时主机'), findsOneWidget);
      await tester.tap(find.text('检查只读可用性'));
      await tester.pumpAndSettle();
      expect(calls, ['profile', 'authorizeFixture', 'availability']);
      await tester.tap(find.text('取消并清除授权'));
      await tester.pumpAndSettle();
      expect(calls.last, 'cancel');
      expect(find.text('已取消'), findsOneWidget);
      expect(
        tester.widget<OutlinedButton>(find.byType(OutlinedButton)).onPressed,
        isNull,
      );
      expect(calls.contains('launch'), false);
      expect(calls.contains('start'), false);
    },
  );
  test('profile scope only, malformed config and nonexplicit action do not authorize', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return {...profile(), 'token': hex};
    });
    final c = NativeQAAvailabilityController(channel: channel);
    expect(await c.authorize(explicit: false), 'unavailable');
    expect(await c.check(explicit: true), 'unavailable');
    expect(calls, isEmpty);
    expect(await c.authorize(explicit: true), 'unavailable');
    expect(calls, ['profile']);
    expect(c.authorized, false);
  });
  test(
    'late profile after cancel never starts picker or network proof',
    () async {
      final pending = Completer<Map<String, dynamic>>(), calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'profile') return pending.future;
        return {'state': 'cancelled'};
      });
      final c = NativeQAAvailabilityController(channel: channel);
      final authorizing = c.authorize(explicit: true);
      await c.cancel();
      pending.complete(profile());
      expect(await authorizing, 'unavailable');
      expect(calls, ['profile', 'cancel']);
      expect(c.authorized, false);
    },
  );
}
