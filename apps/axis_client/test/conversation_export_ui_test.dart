// Real AxisApp menu -> exact synthetic managed snapshot -> fake save panel.
// No installed app, actual conversation, selector, filesystem or network.
import 'dart:async';
import 'dart:convert';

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
    return super.stateFor(id);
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

Future<void> open(WidgetTester tester, ExportApi api, ExportSave? save) async {
  tester.view.physicalSize = const Size(1250, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    AxisApp(
      apiFactory: (_) => api,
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
  await tester.tap(find.byKey(const ValueKey('axis-workspace-more-menu')));
  await tester.pumpAndSettle();
}

Future<void> dispose(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

void main() {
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
