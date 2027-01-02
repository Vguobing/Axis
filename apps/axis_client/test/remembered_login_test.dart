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

class AutomaticLoginFake extends LoginFake {
  AutomaticLoginFake(
    super.trace, {
    this.journalChanged = false,
    this.journalAdvertised = true,
    super.reject,
  });
  final bool journalChanged, journalAdvertised;
  @override
  String? get verifiedRuntimeId => 'a' * 64;
  @override
  String? get verifiedJournalId => (journalChanged ? 'c' : 'b') * 64;
  @override
  Future<Json> health() async {
    trace.add('health');
    return {
      'protocol': 1,
      'mode': 'local-demo-marker',
      'capabilities': [
        'host-proof-v1',
        if (journalAdvertised) 'journal-proof-v1',
      ],
    };
  }

  @override
  void setToken(String token) {
    trace.add('bearer');
    super.setToken(token);
  }

  @override
  Future<Json> stateFor(String? id) async {
    final result = await super.stateFor(id);
    result['device'] = {'id': 'host-admin', 'name': 'QA', 'role': 'admin'};
    return result;
  }
}

void main() {
  testWidgets(
    'managed startup enters directly only after stored scope, health, and journal proof',
    (tester) async {
      if (!Platform.isMacOS) return;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const host = MethodChannel('axis/local-host');
      const credential = MethodChannel('axis/credential');
      final trace = <String>[];
      messenger.setMockMethodCallHandler(host, (call) async {
        trace.add(call.method);
        return {'state': 'requested'};
      });
      messenger.setMockMethodCallHandler(credential, (call) async {
        trace.add(call.method);
        return switch (call.method) {
          'rememberedStatus' || 'automaticEntryStatus' => true,
          'restoreAutomatic' => {
            'token': 'X' * 43,
            'runtimeId': 'a' * 64,
            'journalId': 'b' * 64,
          },
          _ => null,
        };
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(host, null);
        messenger.setMockMethodCallHandler(credential, null);
      });
      final fake = AutomaticLoginFake(trace);
      await tester.pumpWidget(
        AxisApp(
          apiFactory: (_) => fake,
          integratedMacChrome: true,
          useNativeCredential: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        trace,
        containsAllInOrder([
          'launch',
          'automaticEntryStatus',
          'health',
          'restoreAutomatic',
          'proof',
          'bearer',
          'state',
        ]),
      );
      expect(trace, isNot(contains('prompt')));
      expect(trace, isNot(contains('commitRemembered')));
      expect(find.widgetWithText(FilledButton, '连接'), findsNothing);
      expect(fake.requestKeys, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  for (final failure in [
    'legacy',
    'missing journal',
    'mismatched journal',
    'rejected proof',
    'unavailable restoration',
    'alternate address',
    'cancel',
  ]) {
    testWidgets('automatic entry fails closed: $failure', (tester) async {
      if (!Platform.isMacOS) return;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const host = MethodChannel('axis/local-host');
      const credential = MethodChannel('axis/credential');
      final trace = <String>[];
      final delayed = Completer<Object?>();
      messenger.setMockMethodCallHandler(host, (call) async {
        trace.add(call.method);
        return {'state': 'requested'};
      });
      messenger.setMockMethodCallHandler(credential, (call) async {
        trace.add(call.method);
        return switch (call.method) {
          'rememberedStatus' => true,
          'automaticEntryStatus' => failure != 'legacy',
          'restoreAutomatic' =>
            failure == 'cancel'
                ? await delayed.future
                : failure == 'unavailable restoration'
                ? null
                : {
                    'token': 'X' * 43,
                    'runtimeId': 'a' * 64,
                    'journalId': 'b' * 64,
                  },
          _ => null,
        };
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(host, null);
        messenger.setMockMethodCallHandler(credential, null);
      });
      final fake = AutomaticLoginFake(
        trace,
        journalChanged: failure == 'mismatched journal',
        journalAdvertised: failure != 'missing journal',
        reject: failure == 'rejected proof',
      );
      await tester.pumpWidget(
        AxisApp(
          apiFactory: (_) => fake,
          integratedMacChrome: true,
          useNativeCredential: true,
          initialAddress: failure == 'alternate address'
              ? 'http://127.0.0.1:9000'
              : 'http://127.0.0.1:8788',
        ),
      );
      if (failure == 'cancel') {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        expect(trace, contains('restoreAutomatic'));
        expect(find.widgetWithText(FilledButton, '连接'), findsNothing);
        await tester.tap(find.text('取消自动连接'));
        delayed.complete({
          'token': 'X' * 43,
          'runtimeId': 'a' * 64,
          'journalId': 'b' * 64,
        });
      }
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, '连接'), findsOneWidget);
      expect(trace, isNot(contains('bearer')));
      expect(trace, isNot(contains('state')));
      expect(trace, isNot(contains('prompt')));
      expect(trace, isNot(contains('commitRemembered')));
      if (['legacy', 'alternate address'].contains(failure)) {
        expect(trace, isNot(contains('health')));
      }
      if (failure == 'missing journal') {
        expect(trace, isNot(contains('restoreAutomatic')));
      }
      if (failure == 'cancel') expect(trace, isNot(contains('proof')));
      expect(fake.requestKeys, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  testWidgets(
    'legacy remembered manual proof records identity and next startup restores it',
    (tester) async {
      if (!Platform.isMacOS) return;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const host = MethodChannel('axis/local-host');
      const credential = MethodChannel('axis/credential');
      final trace = <String>[];
      Map? remembered;
      messenger.setMockMethodCallHandler(host, (call) async {
        trace.add(call.method);
        return {'state': 'requested'};
      });
      messenger.setMockMethodCallHandler(credential, (call) async {
        trace.add(call.method);
        switch (call.method) {
          case 'rememberedStatus':
            return true;
          case 'automaticEntryStatus':
            return remembered != null;
          case 'restoreRemembered':
            return 'X' * 43;
          case 'commitRemembered':
            expect(
              trace,
              containsAllInOrder([
                'health',
                'restoreRemembered',
                'proof',
                'bearer',
                'state',
                'commitRemembered',
              ]),
            );
            final args = call.arguments as Map;
            expect(args['endpoint'], 'http://127.0.0.1:8788');
            expect(args['runtimeId'], 'a' * 64);
            expect(args['journalId'], 'b' * 64);
            remembered = {
              'runtimeId': args['runtimeId'],
              'journalId': args['journalId'],
              'token': 'X' * 43,
            };
            return true;
          case 'automaticEntryMatches':
            return true;
          case 'authorizationStatus':
            return {'state': 'saved'};
          case 'restoreAutomatic':
            return remembered;
          default:
            return null;
        }
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(host, null);
        messenger.setMockMethodCallHandler(credential, null);
      });
      final first = AutomaticLoginFake(trace);
      await tester.pumpWidget(
        AxisApp(
          apiFactory: (_) => first,
          integratedMacChrome: true,
          useNativeCredential: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(trace, isNot(contains('health')));
      await tester.ensureVisible(find.widgetWithText(FilledButton, '连接'));
      await tester.tap(find.widgetWithText(FilledButton, '连接'));
      await tester.pumpAndSettle();
      expect(remembered, isNotNull);
      expect(find.textContaining('下次启动将安全核验后直接进入。'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      trace.clear();
      final reopened = AutomaticLoginFake(trace);
      await tester.pumpWidget(
        AxisApp(
          apiFactory: (_) => reopened,
          integratedMacChrome: true,
          useNativeCredential: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        trace,
        containsAllInOrder([
          'launch',
          'automaticEntryStatus',
          'health',
          'restoreAutomatic',
          'proof',
          'bearer',
          'state',
        ]),
      );
      expect(trace, isNot(contains('commitRemembered')));
      expect(find.widgetWithText(FilledButton, '连接'), findsNothing);
      expect(first.requestKeys, isEmpty);
      expect(reopened.requestKeys, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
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
