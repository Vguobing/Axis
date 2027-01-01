import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:axis_client/axis_theme.dart';
import 'package:axis_client/remote_axis_home.dart';
import 'package:flutter/rendering.dart';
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
  bool maintenanceEnabled = false;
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
  Future<bool> maintenanceAvailable() async => maintenanceEnabled;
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

JsonMap message(String sid, int seq, String body) => {
  'seq': seq,
  'id': 'm-$seq',
  'sessionId': sid,
  'role': 'user',
  'body': body,
  'createdAt': now - 1000,
  'actionId': null,
};
typedef JsonMap = Map<String, Object?>;
JsonMap readState({
  String sid = 's1',
  int sequence = 0,
  int serverTime = now,
}) => {
  'device': {'id': actor, 'name': 'iPhone', 'role': 'approver'},
  'sessions': [],
  'actions': [],
  'events': sequence == 0
      ? []
      : [
          {'seq': sequence},
        ],
  'sequence': sequence,
  'serverTime': serverTime,
  'workbench': {
    'mode': 'scripted-demo',
    'modelCalls': 0,
    'projects': [
      {'id': 'p1', 'name': '真实记录项目', 'createdAt': now - 5000},
    ],
    'sessions': [
      {
        'id': 's1',
        'projectId': 'p1',
        'title': '第一会话',
        'updatedAt': now,
        'messageCount': 3,
        'pendingCount': 1,
      },
      {
        'id': 's2',
        'projectId': 'p1',
        'title': '第二会话',
        'updatedAt': now,
        'messageCount': 1,
        'pendingCount': 0,
      },
    ],
    'selectedSessionId': sid,
    'messages': sid == 's1'
        ? [message('s1', 5, '现有消息一'), message('s1', 6, '现有消息二')]
        : [message('s2', 7, '第二个会话的记录')],
    'actions': sid == 's1'
        ? [
            {
              'id': 'a1',
              'sessionId': 's1',
              'kind': 'demo_marker',
              'title': '已有审批',
              'description': '无害记录',
              'revision': 1,
              'digest': 'e' * 64,
              'status': 'pending',
              'createdAt': now - 1000,
              'decidedAt': null,
              'decidedBy': null,
              'effectCount': 0,
            },
          ]
        : [],
  },
};
JsonMap envelope(
  String field,
  Object? value, {
  String id = actor,
  int? generation = 2,
}) => {
  'handle': handle,
  'scope': scope,
  'actorId': id,
  'generation': generation,
  field: value,
};
FakeNative readonlyNative() {
  final r = {
    ...expired(),
    'credentialIssuedAt': now - 1,
    'expiresAt': now + ttl - 1,
    'status': 'ready',
  };
  return FakeNative()
    ..replies.addAll({
      'prepareReconnect': r,
      'reconnect': {
        ...r,
        'name': 'iPhone',
        'saved': true,
        'status': 'verified',
      },
      'workbenchState': envelope('state', readState()),
      'workbenchHistory': envelope('history', {
        'sessionId': 's1',
        'messages': [message('s1', 2, '更早的记录')],
        'hasMore': false,
        'nextBeforeSeq': null,
      }),
    });
}

Future<void> openReadonly(WidgetTester t, FakeNative n) async {
  await page(t, n);
  await tap(t, 'v2-check-saved');
  await tap(t, 'v2-reconnect');
}

Future<void> visualCandidate(WidgetTester t, FakeNative n, String dir) async {
  final repaint = GlobalKey();
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final theme = AxisTheme.create(Brightness.dark);
  var actualTheme = theme;
  await t.runAsync(() async {
    final file = File('/System/Library/Fonts/STHeiti Medium.ttc');
    if (await file.exists()) {
      final font = FontLoader('AxisReadVisualQA')
        ..addFont(file.readAsBytes().then(ByteData.sublistView));
      await font.load();
      actualTheme = theme.copyWith(
        textTheme: theme.textTheme.apply(fontFamily: 'AxisReadVisualQA'),
        primaryTextTheme: theme.primaryTextTheme.apply(
          fontFamily: 'AxisReadVisualQA',
        ),
      );
    }
    final icons = File(
      'build/macos/Build/Products/Debug/Axis.app/Contents/Frameworks/App.framework/Versions/A/Resources/flutter_assets/fonts/MaterialIcons-Regular.otf',
    );
    if (await icons.exists()) {
      final f = FontLoader('MaterialIcons')
        ..addFont(icons.readAsBytes().then(ByteData.sublistView));
      await f.load();
    }
  });
  await t.pumpWidget(
    RepaintBoundary(
      key: repaint,
      child: MaterialApp(
        theme: actualTheme,
        debugShowCheckedModeBanner: false,
        home: RemoteAxisHome(
          english: false,
          bindingNative: n,
          pollInterval: Duration.zero,
          now: () => now,
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await tap(t, 'remote-durable-binding');
  await tap(t, 'v2-check-saved');
  await tap(t, 'v2-reconnect');
  await tap(t, 'v2-workbench-open');
  await t.ensureVisible(key('v2-workbench-session'));
  await t.pumpAndSettle();
  await t.runAsync(() async {
    final b =
        repaint.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await b.toImage(pixelRatio: 1);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final output = Directory(dir);
      await output.create(recursive: true);
      await File('${output.path}/v2-readonly-dark.png')
          .writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
  expect(t.takeException(), isNull);
}

JsonMap maintenanceList() => {
  'handle': handle,
  'scope': scope,
  'actorId': actor,
  'currentGeneration': 9,
  'storedCount': 8,
  'freeSlots': 0,
  'obsolete': [
    {'generation': 2, 'credentialIssuedAt': now - ttl * 7},
    {'generation': 3, 'credentialIssuedAt': now - ttl * 6},
  ],
  'status': 'listed',
};
JsonMap maintenancePlan() => {
  'handle': handle,
  'scope': scope,
  'actorId': actor,
  'currentGeneration': 9,
  'targetGeneration': 2,
  'targetIssuedAt': now - ttl * 7,
  'freeSlotsAfter': 1,
  'status': 'cleanup_ready',
};
JsonMap maintenanceDone() => {
  'handle': handle,
  'scope': scope,
  'actorId': actor,
  'currentGeneration': 9,
  'targetGeneration': 2,
  'result': 'deleted',
  'freeSlots': 1,
  'status': 'cleanup_verified',
};
JsonMap maintenanceRecovery() => {
  'handle': handle,
  'scope': scope,
  'actorId': actor,
  'name': 'iPhone',
  'actorCreatedAt': now - ttl * 7,
  'credentialIssuedAt': now - 1,
  'expiresAt': now - 1 + ttl,
  'generation': 9,
  'status': 'recovery_ready',
};
FakeNative maintenanceNative() => FakeNative()
  ..maintenanceEnabled = true
  ..replies.addAll({
    'maintenanceList': maintenanceList(),
    'maintenancePlan': maintenancePlan(),
    'maintenanceConfirm': maintenanceDone(),
    'recoveryPreview': maintenanceRecovery(),
    'recoveryConfirm': {
      ...maintenanceRecovery(),
      'saved': true,
      'status': 'recovered',
    },
  });
Future<void> openMaintenance(WidgetTester t, FakeNative n) async {
  await page(t, n);
  await tap(t, 'v2-maintenance-open');
}

void main() {
  final visualDir = Platform.environment['AXIS_V2_READ_VISUAL_QA_DIR'];
  if (visualDir != null) {
    testWidgets(
      'synthetic actual theme screenshot of read-only workbench',
      (t) async => visualCandidate(t, readonlyNative(), visualDir),
    );
  }
  testWidgets(
    'unsigned/default unavailable profile has no durable entry or extra secret action',
    (t) async {
      final n = FakeNative()..enabled = false;
      await page(t, n);
      expect(n.availableCalls, 1);
      expect(n.calls, isEmpty);
      expect(key('remote-durable-binding'), findsNothing);
      expect(key('v2-maintenance-open'), findsNothing);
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
  testWidgets(
    'verified native handle opens explicit read-only workbench, reads older history and switches exact session',
    (t) async {
      final n = readonlyNative();
      await openReadonly(t, n);
      expect(n.calls, ['prepareReconnect', 'reconnect']);
      await tap(t, 'v2-workbench-open');
      expect(n.calls.last, 'workbenchState');
      expect(n.args.last, {
        'handle': handle,
        'sessionId': null,
        'timeoutMs': 15000,
      });
      expect(find.textContaining('远程工作台 · 只读'), findsOneWidget);
      expect(find.textContaining('绑定一次，按需安全续期'), findsNothing);
      expect(find.text('现有消息一'), findsOneWidget);
      expect(find.text('已有审批'), findsOneWidget);
      expect(find.text('等待处理'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.widgetWithText(FilledButton, '批准'), findsNothing);
      await tap(t, 'v2-workbench-older');
      expect(n.calls.last, 'workbenchHistory');
      expect(n.args.last, {
        'handle': handle,
        'sessionId': 's1',
        'beforeSeq': 5,
        'limit': 50,
        'timeoutMs': 15000,
      });
      expect(find.text('更早的记录'), findsOneWidget);
      expect(key('v2-workbench-older'), findsNothing);
      n.replies['workbenchState'] = envelope('state', readState(sid: 's2'));
      await t.ensureVisible(key('v2-workbench-session'));
      await t.tap(key('v2-workbench-session'));
      await t.pumpAndSettle();
      await t.tap(find.text('真实记录项目 · 第二会话').last);
      await t.pumpAndSettle();
      expect(n.args.last['sessionId'], 's2');
      expect(find.text('第二个会话的记录'), findsOneWidget);
      expect(find.text('更早的记录'), findsNothing);
      expect(n.calls.where((m) => m == 'workbenchState').length, 2);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'wrong native actor/generation or regressed state rejects read-only content and clears session',
    (t) async {
      final n = readonlyNative();
      n.replies['workbenchState'] = envelope('state', readState(sequence: 1));
      await openReadonly(t, n);
      await tap(t, 'v2-workbench-open');
      expect(find.text('现有消息一'), findsOneWidget);
      n.replies['workbenchState'] = envelope('state', readState(sequence: 0));
      await tap(t, 'v2-workbench-refresh');
      expect(find.text('现有消息一'), findsNothing);
      expect(key('v2-check-saved'), findsOneWidget);
      expect(n.calls.last, 'close');
      n.replies['workbenchState'] = envelope(
        'state',
        readState(),
        generation: 3,
      );
      await tap(t, 'v2-check-saved');
      await tap(t, 'v2-reconnect');
      await tap(t, 'v2-workbench-open');
      expect(find.text('现有消息一'), findsNothing);
      expect(n.calls.last, 'close');
    },
  );
  testWidgets(
    'wrong history session never merges with current session; late background state does not return',
    (t) async {
      final n = readonlyNative();
      await openReadonly(t, n);
      await tap(t, 'v2-workbench-open');
      n.replies['workbenchHistory'] = envelope('history', {
        'sessionId': 's2',
        'messages': [message('s2', 2, '禁止混入')],
        'hasMore': false,
        'nextBeforeSeq': null,
      });
      await tap(t, 'v2-workbench-older');
      expect(find.text('禁止混入'), findsNothing);
      expect(find.text('现有消息一'), findsNothing);
      await tap(t, 'v2-check-saved');
      await tap(t, 'v2-reconnect');
      n.deferMethod = 'workbenchState';
      n.deferred = Completer<Object?>();
      await t.ensureVisible(key('v2-workbench-open'));
      await t.tap(key('v2-workbench-open'));
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      n.deferred!.complete(envelope('state', readState()));
      await t.pumpAndSettle();
      expect(find.text('现有消息一'), findsNothing);
      expect(key('v2-check-saved'), findsOneWidget);
    },
  );
  testWidgets(
    'maintenance gate is absent by default; exact old generation requires independent consent and leaves current intact',
    (t) async {
      final n = maintenanceNative();
      await openMaintenance(t, n);
      expect(n.calls, isEmpty);
      await tap(t, 'v2-maint-list');
      expect(n.calls, ['maintenanceList']);
      expect(find.textContaining('0 / 8'), findsOneWidget);
      expect(key('v2-maint-plan-9'), findsNothing);
      await tap(t, 'v2-maint-plan-2');
      expect(n.calls, ['maintenanceList', 'maintenancePlan']);
      expect(n.args[1], {'handle': handle, 'generation': 2});
      expect(find.textContaining('仅清理第 2 代旧授权'), findsOneWidget);
      await tap(t, 'v2-maint-cleanup');
      expect(n.calls, [
        'maintenanceList',
        'maintenancePlan',
        'maintenanceConfirm',
      ]);
      expect(n.args[2], {'handle': handle, 'confirmed': true});
      expect(find.textContaining('当前授权保留'), findsOneWidget);
      expect(key('v2-maint-cleanup'), findsNothing);
    },
  );
  testWidgets(
    'maintenance wrong scope or generation never exposes cleanup confirmation',
    (t) async {
      final n = maintenanceNative();
      n.replies['maintenancePlan'] = {
        ...maintenancePlan(),
        'targetGeneration': 9,
      };
      await openMaintenance(t, n);
      await tap(t, 'v2-maint-list');
      await tap(t, 'v2-maint-plan-2');
      expect(n.calls, ['maintenanceList', 'maintenancePlan', 'close']);
      expect(key('v2-maint-cleanup'), findsNothing);
      expect(key('v2-maint-list'), findsOneWidget);
    },
  );
  testWidgets('maintenance unknown deletion does not retry or claim success', (
    t,
  ) async {
    final n = maintenanceNative();
    n.replies['maintenanceConfirm'] = PlatformException(code: 'delete_unknown');
    await openMaintenance(t, n);
    await tap(t, 'v2-maint-list');
    await tap(t, 'v2-maint-plan-2');
    await tap(t, 'v2-maint-cleanup');
    expect(find.textContaining('结果尚未确认'), findsOneWidget);
    expect(n.calls, [
      'maintenanceList',
      'maintenancePlan',
      'maintenanceConfirm',
      'close',
    ]);
    await t.pump(const Duration(seconds: 10));
    expect(n.calls.length, 4);
  });
  testWidgets(
    'maintenance same actor recovery preview requires explicit confirmation; no new pairing',
    (t) async {
      final n = maintenanceNative();
      await openMaintenance(t, n);
      await tap(t, 'v2-maint-recovery');
      expect(n.calls, ['recoveryPreview']);
      expect(key('v2-maint-confirm-recovery'), findsOneWidget);
      expect(n.scans, 0);
      await tap(t, 'v2-maint-confirm-recovery');
      expect(n.calls, ['recoveryPreview', 'recoveryConfirm']);
      expect(find.textContaining('同一设备授权已安全恢复'), findsOneWidget);
      expect(n.scans, 0);
    },
  );
  testWidgets(
    'maintenance late cleanup result after app background never claims success or resubmits',
    (t) async {
      final n = maintenanceNative()
        ..deferMethod = 'maintenanceConfirm'
        ..deferred = Completer<Object?>();
      await openMaintenance(t, n);
      await tap(t, 'v2-maint-list');
      await tap(t, 'v2-maint-plan-2');
      await t.ensureVisible(key('v2-maint-cleanup'));
      await t.tap(key('v2-maint-cleanup'));
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await t.pump();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      n.deferred!.complete(maintenanceDone());
      await t.pumpAndSettle();
      expect(n.calls.where((m) => m == 'maintenanceConfirm').length, 1);
      expect(find.textContaining('当前授权保留'), findsNothing);
      expect(key('v2-maint-list'), findsOneWidget);
    },
  );
}
