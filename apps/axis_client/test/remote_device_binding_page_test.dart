import 'dart:async';
import 'dart:convert';

import 'package:axis_client/remote_axis_home.dart';
import 'package:axis_client/remote_device_binding_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const now = 1800000000000;
const actor = 'remote-12345678-1234-4234-9234-123456789abc';
const handle = 'abcdefff-1111-4222-8333-444444444444';
const ttl = 86400000;
final scope = <String, Object?>{
  'endpoint': 'https://192.168.2.8:8799',
  'tlsFingerprint': 'a' * 64,
  'runtimeId': 'b' * 64,
  'journalId': 'c' * 64,
};
final invite = jsonEncode({
  'v': 2,
  ...scope,
  'mode': 'enroll',
  'target': null,
  'code': 'A' * 43,
  'expiresAt': now + 60000,
});
Map<String, Object?> expired() => {
  'handle': handle,
  'scope': scope,
  'actorId': actor,
  'actorCreatedAt': now - 2 * ttl,
  'credentialIssuedAt': now - ttl - 1,
  'expiresAt': now - 1,
  'generation': 2,
  'status': 'renewal_required',
};
Map<String, Object?> renewed() => {
  'handle': handle,
  'scope': scope,
  'actorId': actor,
  'name': 'iPhone',
  'actorCreatedAt': now - 2 * ttl,
  'credentialIssuedAt': now,
  'expiresAt': now + ttl,
  'generation': 3,
  'saved': false,
  'status': 'renewed_unstored',
};
Map<String, Object?> saved({int? created, int? generation = 3}) => {
  'scope': scope,
  'actorId': actor,
  'fingerprint': 'd' * 64,
  'actorCreatedAt': created ?? now - 2 * ttl,
  'credentialIssuedAt': now,
  'slot': 2,
  'generation': generation,
  'saved': true,
};

class FakeNative implements RemoteBindingNative {
  bool enabled = true;
  int availableCalls = 0, scans = 0, cancels = 0;
  final calls = <String>[];
  final args = <Map<String, Object?>>[];
  final replies = <String, Object?>{};
  Completer<Object?>? deferred;
  String? deferMethod;
  @override
  Future<bool> available() async {
    availableCalls++;
    return enabled;
  }

  @override
  Future<Object?> call(String method, Map<String, Object?> arguments) async {
    calls.add(method);
    args.add(Map.of(arguments));
    if (method == deferMethod) return deferred!.future;
    final result = replies[method];
    if (result is Exception) throw result;
    return result;
  }

  @override
  Future<String?> scan({required bool english}) async {
    scans++;
    return invite;
  }

  @override
  Future<void> cancelScan() async {
    cancels++;
  }
}

Finder key(String value) => find.byKey(ValueKey(value));
Future<void> tap(WidgetTester t, String k) async {
  await t.ensureVisible(key(k));
  await t.tap(key(k));
  await t.pumpAndSettle();
}

Future<void> page(WidgetTester t, FakeNative n) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    MaterialApp(
      home: RemoteAxisHome(
        english: false,
        bindingNative: n,
        pollInterval: Duration.zero,
        now: () => now,
      ),
    ),
  );
  await t.pumpAndSettle();
  if (n.enabled) await tap(t, 'remote-durable-binding');
}

void main() {
  testWidgets(
    'unsigned/default unavailable profile has no durable entry or extra secret action',
    (t) async {
      final n = FakeNative()..enabled = false;
      await page(t, n);
      expect(n.availableCalls, 1);
      expect(n.calls, isEmpty);
      expect(key('remote-durable-binding'), findsNothing);
      expect(n.scans, 0);
    },
  );
  testWidgets(
    'expired selected device requires explicit renewal and separate save, then truthful status',
    (t) async {
      final n = FakeNative()
        ..replies.addAll({
          'prepareReconnect': expired(),
          'renew': renewed(),
          'save': saved(),
        });
      await page(t, n);
      expect(n.calls, isEmpty);
      await tap(t, 'v2-check-saved');
      expect(n.calls, ['prepareReconnect']);
      expect(key('v2-renew'), findsOneWidget);
      expect(key('v2-save'), findsNothing);
      expect(n.scans, 0);
      await tap(t, 'v2-renew');
      expect(n.calls, ['prepareReconnect', 'renew']);
      expect(n.args[1], {
        'handle': handle,
        'confirmed': true,
        'timeoutMs': 20000,
      });
      expect(key('v2-verified'), findsNothing);
      await tap(t, 'v2-save');
      expect(n.calls, ['prepareReconnect', 'renew', 'save']);
      expect(n.args[2], {'handle': handle, 'confirmed': true});
      expect(key('v2-verified'), findsOneWidget);
      expect(find.textContaining('尚未连接远程工作台'), findsOneWidget);
      expect(n.scans, 0);
      await tap(t, 'v2-check-again');
      expect(key('remote-durable-binding'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'initial scan only stages, explicit host verification then binding and separate save',
    (t) async {
      final n = FakeNative()
        ..replies.addAll({
          'prepare': {
            'handle': handle,
            'scope': scope,
            'mode': 'enroll',
            'name': 'iPhone',
            'expiresAt': now + 60000,
          },
          'confirm': {
            'handle': handle,
            'scope': scope,
            'actorId': actor,
            'name': 'iPhone',
            'actorCreatedAt': now,
            'credentialIssuedAt': now,
            'expiresAt': now + ttl,
            'saved': false,
          },
          'save': saved(created: now, generation: null),
        });
      await page(t, n);
      await tap(t, 'v2-new-device');
      await tap(t, 'v2-scan');
      expect(n.scans, 1);
      expect(n.calls, isEmpty);
      await tap(t, 'v2-prepare-enroll');
      expect(n.calls, ['prepare']);
      expect(n.args[0]['invitationJson'], invite);
      await tap(t, 'v2-confirm-enroll');
      expect(n.calls, ['prepare', 'confirm']);
      expect(n.args[1]['confirmed'], true);
      expect(n.args[1]['permitNewKey'], true);
      expect(key('v2-verified'), findsNothing);
      await tap(t, 'v2-save');
      expect(n.calls, ['prepare', 'confirm', 'save']);
      expect(key('v2-verified'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'wrong renewal actor never saves and unknown result never repeats automatically',
    (t) async {
      final n = FakeNative()
        ..replies.addAll({
          'prepareReconnect': expired(),
          'renew': {
            ...renewed(),
            'actorId': 'remote-12345678-1234-4234-9234-123456789abd',
          },
        });
      await page(t, n);
      await tap(t, 'v2-check-saved');
      await tap(t, 'v2-renew');
      expect(n.calls, ['prepareReconnect', 'renew', 'close']);
      expect(key('v2-save'), findsNothing);
      expect(key('v2-verified'), findsNothing);
      expect(find.textContaining('结果尚未确认'), findsOneWidget);
      await t.pump(const Duration(seconds: 5));
      expect(n.calls, ['prepareReconnect', 'renew', 'close']);
    },
  );
  testWidgets(
    'initial binding unknown is not repeated; original saved authorization can be checked',
    (t) async {
      final n = FakeNative()
        ..replies.addAll({
          'prepare': {
            'handle': handle,
            'scope': scope,
            'mode': 'enroll',
            'name': 'iPhone',
            'expiresAt': now + 60000,
          },
          'confirm': PlatformException(code: 'outcome_unknown'),
        });
      await page(t, n);
      await tap(t, 'v2-new-device');
      await tap(t, 'v2-scan');
      await tap(t, 'v2-prepare-enroll');
      await tap(t, 'v2-confirm-enroll');
      expect(n.calls, ['prepare', 'confirm', 'close']);
      final button = t.widget<OutlinedButton>(key('v2-new-device'));
      expect(button.onPressed, isNull);
      expect(key('v2-check-saved'), findsOneWidget);
      expect(key('v2-save'), findsNothing);
    },
  );
  testWidgets(
    'late renewal response after background cannot save or reappear',
    (t) async {
      final n = FakeNative()
        ..replies['prepareReconnect'] = expired()
        ..deferMethod = 'renew'
        ..deferred = Completer<Object?>();
      await page(t, n);
      await tap(t, 'v2-check-saved');
      await t.ensureVisible(key('v2-renew'));
      await t.tap(key('v2-renew'));
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      n.deferred!.complete(renewed());
      await t.pumpAndSettle();
      expect(n.calls.where((m) => m == 'renew').length, 1);
      expect(n.calls.contains('save'), false);
      expect(key('v2-save'), findsNothing);
      expect(key('v2-verified'), findsNothing);
    },
  );
  testWidgets(
    'renew result arriving while inactive cannot expose a second submit',
    (t) async {
      final n = FakeNative()
        ..replies['prepareReconnect'] = expired()
        ..deferMethod = 'renew'
        ..deferred = Completer<Object?>();
      await page(t, n);
      await tap(t, 'v2-check-saved');
      await t.ensureVisible(key('v2-renew'));
      await t.tap(key('v2-renew'));
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      n.deferred!.complete(renewed());
      await t.pumpAndSettle();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(n.calls.where((m) => m == 'renew').length, 1);
      expect(key('v2-renew'), findsNothing);
      expect(key('v2-save'), findsNothing);
      expect(key('v2-check-saved'), findsOneWidget);
      expect(find.textContaining('结果尚未确认'), findsOneWidget);
    },
  );

  testWidgets(
    'unexpired exact selected generation verifies without changing anything',
    (t) async {
      final r = {
        ...expired(),
        'credentialIssuedAt': now - 1,
        'expiresAt': now + ttl - 1,
        'status': 'ready',
      };
      final n = FakeNative()
        ..replies.addAll({
          'prepareReconnect': r,
          'reconnect': {
            ...r,
            'name': 'iPhone',
            'saved': true,
            'status': 'verified',
          },
        });
      await page(t, n);
      await tap(t, 'v2-check-saved');
      await tap(t, 'v2-reconnect');
      expect(n.calls, ['prepareReconnect', 'reconnect']);
      expect(key('v2-verified'), findsOneWidget);
      expect(n.scans, 0);
    },
  );
}
