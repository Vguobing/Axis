import 'dart:io';
import 'dart:async';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'workbench_test.dart' show WorkbenchFake;

class LoginFake extends WorkbenchFake {
  LoginFake(this.trace, {this.reject = false}) : super('http://127.0.0.1:8788');
  final List<String> trace;
  final bool reject;
  @override
  Future<Json> health() async {
    trace.add('health');
    return {
      'protocol': 1,
      'mode': 'local-demo-marker',
      'capabilities': ['host-proof-v1'],
    };
  }

  @override
  Future<void> verifyAdminHost(String credential, Json health) async {
    trace.add('proof');
    if (reject) throw const AxisApiError(403, 'unverified_host', 'Not trusted');
  }

  @override
  Future<Json> stateFor(String? id) async {
    trace.add('state');
    return super.stateFor(id);
  }
}

void main() {
  const channel = MethodChannel('axis/credential');
  testWidgets(
    'remembered access is read only after explicit Connect and never before health',
    (tester) async {
      if (!Platform.isMacOS) return;
      final trace = <String>[];
      final fake = LoginFake(trace);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        trace.add(call.method);
        switch (call.method) {
          case 'rememberedStatus':
            return true;
          case 'restoreRemembered':
            return 'synthetic-token';
          case 'commitRemembered':
            return true;
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        AxisApp(
          apiFactory: (_) => fake,
          useNativeCredential: true,
          autoLaunchLocalHost: false,
          requireManagedHostProof: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(trace, ['rememberedStatus']);
      await tester.ensureVisible(find.widgetWithText(FilledButton, '连接'));
      await tester.ensureVisible(find.widgetWithText(FilledButton, '连接'));
      await tester.tap(find.widgetWithText(FilledButton, '连接'));
      await tester.pumpAndSettle();
      expect(
        trace.indexOf('health'),
        lessThan(trace.indexOf('restoreRemembered')),
      );
      expect(
        trace.indexOf('restoreRemembered'),
        lessThan(trace.indexOf('proof')),
      );
      expect(trace.indexOf('proof'), lessThan(trace.indexOf('state')));
      expect(
        trace.indexOf('state'),
        lessThan(trace.indexOf('commitRemembered')),
      );
      expect(trace.contains('prompt'), false);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
  testWidgets('failed identity never commits staged bookmark or loads state', (
    tester,
  ) async {
    if (!Platform.isMacOS) return;
    final trace = <String>[];
    final fake = LoginFake(trace, reject: true);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      trace.add(call.method);
      switch (call.method) {
        case 'rememberedStatus':
          return false;
        case 'prompt':
          return 'synthetic-token';
        default:
          return null;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      AxisApp(
        apiFactory: (_) => fake,
        useNativeCredential: true,
        autoLaunchLocalHost: false,
        requireManagedHostProof: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '连接'));
    await tester.pumpAndSettle();
    expect(
      trace,
      containsAllInOrder([
        'rememberedStatus',
        'health',
        'restoreRemembered',
        'prompt',
        'proof',
        'discardRemembered',
      ]),
    );
    expect(trace.contains('commitRemembered'), false);
    expect(trace.contains('state'), false);
    expect(find.textContaining('主机身份未通过验证'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  testWidgets(
    'fast explicit connect restores even if initial remembered status has not returned',
    (tester) async {
      if (!Platform.isMacOS) return;
      final trace = <String>[], delayed = Completer<bool>();
      var checks = 0;
      final fake = LoginFake(trace);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        trace.add(call.method);
        switch (call.method) {
          case 'rememberedStatus':
            checks++;
            return checks == 1 ? await delayed.future : true;
          case 'restoreRemembered':
            return 'synthetic-token';
          case 'commitRemembered':
            return true;
          case 'authorizationStatus':
            return {'state': 'saved'};
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        AxisApp(
          apiFactory: (_) => fake,
          useNativeCredential: true,
          autoLaunchLocalHost: false,
          requireManagedHostProof: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(trace, ['rememberedStatus']);
      await tester.ensureVisible(find.widgetWithText(FilledButton, '连接'));
      await tester.tap(find.widgetWithText(FilledButton, '连接'));
      await tester.pumpAndSettle();
      expect(trace.contains('restoreRemembered'), true);
      expect(trace.contains('prompt'), false);
      delayed.complete(false);
      await tester.pumpAndSettle();
      expect(find.textContaining('已记住本机令牌文件授权'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
  testWidgets(
    'requested bookmark creation failure is visible even after host refresh',
    (tester) async {
      if (!Platform.isMacOS) return;
      final trace = <String>[];
      final fake = LoginFake(trace);
      var status = 'none';
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        trace.add(call.method);
        switch (call.method) {
          case 'rememberedStatus':
            return false;
          case 'restoreRemembered':
            return null;
          case 'prompt':
            return 'synthetic-token';
          case 'commitRemembered':
            status = 'save_failed';
            return false;
          case 'authorizationStatus':
            return {
              'state': status,
              if (status == 'save_failed') 'reason': 'create',
            };
          default:
            return null;
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        AxisApp(
          apiFactory: (_) => fake,
          useNativeCredential: true,
          autoLaunchLocalHost: false,
          requireManagedHostProof: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.widgetWithText(FilledButton, '连接'));
      await tester.tap(find.widgetWithText(FilledButton, '连接'));
      await tester.pumpAndSettle();
      expect(find.textContaining('已连接，但没有记住'), findsWidgets);
      expect(find.textContaining('系统未能创建只读授权'), findsWidgets);
      await tester.tap(find.byTooltip('刷新主机'));
      await tester.pumpAndSettle();
      expect(find.textContaining('系统未能创建只读授权'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
}
