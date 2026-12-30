// Real AxisApp menu -> exact synthetic managed snapshot -> fake save panel.
// No installed app, actual conversation, selector, filesystem or network.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/conversation_export_flow.dart';
import 'package:axis_client/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'outbox_integration_test.dart' show DurableFake, MemoryStore;

class ExportApi extends DurableFake {
  ExportApi() : super(MemoryStore()) {
    msgs[0] = {
      'seq': 1,
      'id': 'first',
      'sessionId': 'session1',
      'role': 'assistant',
      'body': '合成会话正文',
      'createdAt': 1,
      'actionId': null,
    };
  }
  int stateReads = 0, historyReads = 0;
  bool exactAdmin = true;
  @override
  Future<Json> health() async => {
    ...await super.health(),
    'capabilities': [
      'workbench-v1',
      'host-proof-v1',
      'journal-proof-v1',
      'request-recovery-v1',
      'history-v1',
    ],
  };
  @override
  Future<Json> stateFor(String? id) async {
    stateReads++;
    final next = await super.stateFor(id);
    if (!exactAdmin) next['device'] = {'id': 'foreign-admin', 'role': 'admin'};
    return next;
  }

  @override
  Future<AxisHistoryPage> history(
    String session,
    int beforeSeq,
    int limit,
  ) async {
    historyReads++;
    expect(session, 'session1');
    expect(beforeSeq, 1);
    expect(limit, 1);
    return AxisHistoryPage.parse(
      {
        'sessionId': session,
        'messages': [],
        'hasMore': false,
        'nextBeforeSeq': null,
      },
      session,
      beforeSeq,
      limit,
    );
  }
}

class ExportSave implements ConversationSavePlatform {
  final choose = Completer<String?>();
  int selections = 0, commits = 0, cancels = 0;
  String? contents;
  @override
  Future<String?> select({
    required String basename,
    required String digest,
    required int bytes,
    required bool english,
  }) async {
    selections++;
    expect(basename, endsWith('.json'));
    expect(bytes, greaterThan(0));
    expect(digest.length, 64);
    return choose.future;
  }

  @override
  Future<bool> commit(String handle, Uint8List bytes) async {
    commits++;
    contents = utf8.decode(bytes);
    return true;
  }

  @override
  Future<void> cancel(String handle) async {
    cancels++;
  }
}

Future<void> open(
  WidgetTester tester,
  ExportApi api,
  ExportSave? save, {
  bool native = false,
  bool menu = true,
}) async {
  tester.view.physicalSize = const Size(1250, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    AxisApp(
      apiFactory: (_) => api,
      integratedMacChrome: native,
      outboxStore: api.store,
      requireManagedHostProof: true,
      autoLaunchLocalHost: false,
      useNativeCredential: false,
      conversationSavePlatform: save,
    ),
  );
  await tester.enterText(find.byType(TextField).at(1), 'synthetic-token');
  await tester.tap(find.widgetWithText(FilledButton, '连接'));
  await tester.pumpAndSettle();
  if (menu) await openMenu(tester);
}

Future<void> openMenu(WidgetTester tester) async {
  final menu = find.byKey(const ValueKey('axis-workspace-more-menu'));
  if (menu.evaluate().isNotEmpty) {
    await tester.tap(menu);
    await tester.pumpAndSettle();
  }
}

Future<void> dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

void main() {
  const channel = MethodChannel('axis/conversation-export-save');
  final messenger = TestWidgetsFlutterBinding.ensureInitialized();
  final exportItem = find.byKey(const ValueKey('axis-workspace-export-item'));
  final binary = messenger.defaultBinaryMessenger;
  for (final response in <Object?>[
    {'available': true},
    {'available': false},
    {'available': 'true'},
  ]) {
    testWidgets('Mac capability gate exposes only exact true ($response)', (
      tester,
    ) async {
      final calls = <String>[];
      binary.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        expect(call.arguments, isNull);
        if (call.method == 'availability') return response;
        if (call.method == 'cancelAll') return null;
        throw StateError('No panel without explicit user action');
      });
      addTearDown(() => binary.setMockMethodCallHandler(channel, null));
      await open(tester, ExportApi(), null, native: true);
      expect(calls, ['availability']);
      expect(
        exportItem,
        response is Map && response['available'] == true
            ? findsOneWidget
            : findsNothing,
      );
      await dispose(tester);
      expect(calls, ['availability', 'cancelAll']);
    }, skip: !Platform.isMacOS);
  }
  testWidgets(
    'Mac native availability does not run without exact host-admin identity',
    (tester) async {
      final calls = <String>[];
      binary.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return {'available': true};
      });
      addTearDown(() => binary.setMockMethodCallHandler(channel, null));
      await open(tester, ExportApi()..exactAdmin = false, null, native: true);
      expect(calls, isEmpty);
      expect(exportItem, findsNothing);
      await dispose(tester);
    },
    skip: !Platform.isMacOS,
  );
  testWidgets('late old-scope true and new-scope false stay hidden', (
    tester,
  ) async {
    final delayed = Completer<Object?>();
    var probes = 0, cancellations = 0;
    binary.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'availability') {
        return ++probes == 1 ? delayed.future : {'available': false};
      }
      if (call.method == 'cancelAll') {
        cancellations++;
        return null;
      }
      throw StateError('No panel without explicit user action');
    });
    addTearDown(() => binary.setMockMethodCallHandler(channel, null));
    final api = ExportApi();
    await open(tester, api, null, native: true, menu: false);
    expect(probes, 1);
    api.journal = 'b' * 64;
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(probes, 2);
    expect(cancellations, 1);
    delayed.complete({'available': true});
    await tester.pumpAndSettle();
    await openMenu(tester);
    expect(exportItem, findsNothing);
    await dispose(tester);
    expect(cancellations, 2);
  }, skip: !Platform.isMacOS);

  testWidgets(
    'timed-out availability never exposes menu when old true arrives',
    (tester) async {
      final delayed = Completer<Object?>();
      final calls = <String>[];
      binary.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'availability') return delayed.future;
        if (call.method == 'cancelAll') return null;
        throw StateError('Unexpected method');
      });
      addTearDown(() => binary.setMockMethodCallHandler(channel, null));
      await open(tester, ExportApi(), null, native: true, menu: false);
      await tester.pump(const Duration(seconds: 4));
      delayed.complete({'available': true});
      await tester.pumpAndSettle();
      await openMenu(tester);
      expect(exportItem, findsNothing);
      expect(calls, ['availability']);
      await dispose(tester);
      expect(calls, ['availability', 'cancelAll']);
    },
    skip: !Platform.isMacOS,
  );

  testWidgets(
    'native select requires explicit action; cancel and unknown never retry',
    (tester) async {
      final calls = <String>[];
      var selections = 0;
      const id = '01234567-89ab-4cde-8fab-0123456789ab';
      binary.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'availability':
            return {'available': true};
          case 'select':
            final args = call.arguments as Map;
            expect(args.keys.toSet(), {
              'basename',
              'digest',
              'count',
              'english',
            });
            expect(args['basename'], endsWith('.json'));
            expect(args['digest'], hasLength(64));
            expect(args['count'], isPositive);
            return ++selections == 1 ? null : {'handle': id};
          case 'commit':
            final args = call.arguments as Map;
            expect(args.keys.toSet(), {'handle', 'bytes'});
            expect(args['handle'], id);
            expect(utf8.decode(args['bytes'] as Uint8List), contains('合成会话正文'));
            return {'saved': false};
          case 'cancel':
            expect(call.arguments, {'handle': id});
            return null;
          case 'cancelAll':
            return null;
          default:
            throw StateError('Unexpected method');
        }
      });
      addTearDown(() => binary.setMockMethodCallHandler(channel, null));
      await open(tester, ExportApi(), null, native: true);
      expect(calls, ['availability']);
      await tester.tap(exportItem);
      await tester.pumpAndSettle();
      expect(calls, ['availability', 'select']);
      await openMenu(tester);
      await tester.tap(exportItem);
      await tester.pumpAndSettle();
      expect(calls, ['availability', 'select', 'select', 'commit', 'cancel']);
      expect(find.textContaining('无法确认文件保存结果'), findsOneWidget);
      await dispose(tester);
      expect(calls.last, 'cancelAll');
    },
    skip: !Platform.isMacOS,
  );

  testWidgets(
    'normal startup without verified save implementation exposes no export action',
    (tester) async {
      await open(tester, ExportApi(), null);
      expect(
        find.byKey(const ValueKey('axis-workspace-export-item')),
        findsNothing,
      );
      await dispose(tester);
    },
  );
  for (final changed in [false, true]) {
    testWidgets(
      'explicit full export checks journal after save choice (changed=$changed)',
      (tester) async {
        final api = ExportApi(), platform = ExportSave();
        await open(tester, api, platform);
        final initial = api.stateReads;
        await tester.tap(
          find.byKey(const ValueKey('axis-workspace-export-item')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(platform.selections, 1);
        expect(platform.commits, 0);
        expect(api.historyReads, 1);
        expect(api.stateReads, greaterThan(initial));
        if (changed) api.journal = 'c' * 64;
        platform.choose.complete('01234567-89ab-4cde-8fab-0123456789ab');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();
        expect(platform.commits, changed ? 0 : 1);
        expect(platform.cancels, 1);
        if (!changed) {
          expect(platform.contents, contains('合成会话正文'));
          expect(platform.contents, isNot(contains('synthetic-token')));
          expect(find.textContaining('已导出 1 条会话消息'), findsOneWidget);
        }
        await dispose(tester);
      },
    );
  }
}
