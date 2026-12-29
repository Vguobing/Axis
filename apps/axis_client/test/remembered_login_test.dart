import 'dart:io';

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
    expect(trace, [
      'rememberedStatus',
      'health',
      'prompt',
      'proof',
      'discardRemembered',
    ]);
    expect(find.textContaining('主机身份未通过验证'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
