import 'dart:async';
import 'dart:convert';

import 'package:axis_client/axis_api.dart';
import 'package:axis_client/conversation_export.dart';
import 'package:flutter_test/flutter_test.dart';

final scope = (
  runtimeId: 'a' * 64,
  journalId: 'b' * 64,
  actorId: 'host-admin',
  projectId: 'p1',
  sessionId: 's1',
);
final captured = DateTime.utc(2026, 12, 30, 13, 5, 6);
const title = '../私有会话 / <img> 😃';

Json message(int n, {String session = 's1', String? id}) => {
  // Global journal sequence has intentional gaps.
  'seq': n * 3,
  'id': id ?? 'synthetic-message-$n',
  'sessionId': session,
  'role': ['user', 'assistant', 'system'][n % 3],
  'body': 'Message $n\n"quoted" 中文 <script> ```',
  'createdAt': 1700000000000 + n,
  'actionId': 'action-$n',
};

List<Json> rows(int start, int end, {String session = 's1'}) => [
  for (var n = start; n <= end; n++) message(n, session: session),
];

Json workbench(List<Json> all, {int? count}) => {
  'selectedSessionId': 's1',
  'projects': [
    {'id': 'p1', 'name': 'Private project'},
  ],
  'sessions': [
    {
      'id': 's1',
      'projectId': 'p1',
      'title': title,
      'messageCount': count ?? all.length,
    },
  ],
  'messages': all.length <= 100 ? all : all.sublist(all.length - 100),
  'actions': [
    {'token': 'never-export-this-action-secret'},
  ],
  'credentials': {'token': 'never-export-this-host-secret'},
};

ConversationExportSnapshot capture(
  Json data, {
  ConversationExportScope? bound,
}) => ConversationExportSnapshot.capture(
  scope: bound ?? scope,
  workbench: data,
  capturedAt: captured,
);

AxisHistoryPage response(
  String session,
  int cursor,
  int limit,
  List<Json> records,
  bool more,
) => AxisHistoryPage.parse(
  {
    'sessionId': session,
    'messages': records,
    'hasMore': more,
    'nextBeforeSeq': more ? records.first['seq'] : null,
  },
  session,
  cursor,
  limit,
);

Matcher fails(ConversationExportError code) => throwsA(
  isA<ConversationExportException>().having((e) => e.code, 'code', code),
);

class FakeHistory {
  FakeHistory(this.all);
  final List<Json> all;
  final calls = <(String, int, int)>[];

  Future<AxisHistoryPage> read(String session, int cursor, int limit) async {
    calls.add((session, cursor, limit));
    final older = all
        .where((m) => m['sessionId'] == session && (m['seq'] as int) < cursor)
        .toList();
    final more = older.length > limit;
    return response(
      session,
      cursor,
      limit,
      older.sublist(more ? older.length - limit : 0),
      more,
    );
  }
}

void main() {
  test(
    'complete bounded chronological export; append after capture excluded',
    () async {
      final atClick = rows(1, 500);
      final fake = FakeHistory([...atClick, message(501), message(502)]);
      final snapshot = capture(workbench(atClick));
      final document = await snapshot.prepare(
        readHistory: fake.read,
        isCurrent: (value) => value == scope,
      );
      expect(document.messageCount, 500);
      expect(fake.calls.length, 8);
      expect(fake.calls.first, ('s1', 401 * 3, 50));
      expect(fake.calls.last, ('s1', 51 * 3, 50));
      expect(
        document.suggestedBasename,
        'axis-conversation-20261230-130506Z.json',
      );
      final parsed = jsonDecode(document.jsonText) as Json;
      expect(parsed.keys.toSet(), {
        'format',
        'version',
        'title',
        'capturedAt',
        'messageCount',
        'messages',
      });
      expect(parsed['format'], 'axis-conversation');
      expect(parsed['version'], 1);
      expect(parsed['title'], title);
      expect(parsed['capturedAt'], captured.toIso8601String());
      final messages = (parsed['messages'] as List).cast<Json>();
      expect(messages.length, 500);
      for (var index = 0; index < messages.length; index++) {
        final original = atClick[index];
        expect(messages[index], {
          'role': original['role'],
          'body': original['body'],
          'createdAtMillis': original['createdAt'],
        });
      }
      expect(document.jsonText, isNot(contains('never-export')));
      expect(document.jsonText, isNot(contains(scope.runtimeId)));
      expect(document.jsonText, isNot(contains(scope.journalId)));
      expect(document.jsonText, isNot(contains(scope.actorId)));
      expect(document.jsonText, isNot(contains('synthetic-message')));
      expect(document.jsonText, isNot(contains('action-')));
    },
  );

  test(
    'short and empty snapshots; short validates absence of hidden older rows',
    () async {
      final fake = FakeHistory(rows(1, 3));
      final document = await capture(workbench(fake.all))
          .prepare(readHistory: fake.read, isCurrent: (_) => true);
      expect(fake.calls, [('s1', 3, 1)]);
      expect(document.messageCount, 3);
      final empty = await capture(workbench([])).prepare(
        readHistory: (_, _, _) => throw StateError('unexpected read'),
        isCurrent: (_) => true,
      );
      expect(empty.messageCount, 0);
      final hiddenOlder = FakeHistory(rows(1, 4));
      await expectLater(
        capture(workbench(rows(2, 4)))
            .prepare(readHistory: hiddenOlder.read, isCurrent: (_) => true),
        fails(ConversationExportError.incomplete),
      );
    },
  );

  test('snapshot count and tail shape, foreign actor/project, malformed scope, oversized reject', () {
    expect(
      () => capture(workbench(rows(1, 501))),
      fails(ConversationExportError.tooLarge),
    );
    expect(
      () => capture(workbench(rows(1, 99), count: 100)),
      fails(ConversationExportError.incomplete),
    );
    expect(
      () => capture(workbench([], count: 1)),
      fails(ConversationExportError.incomplete),
    );
    expect(
      () => capture(workbench(rows(1, 2, session: 's2'))),
      fails(ConversationExportError.invalidSnapshot),
    );
    expect(
      () => capture(
        workbench(rows(1, 2)),
        bound: (
          runtimeId: '',
          journalId: scope.journalId,
          actorId: scope.actorId,
          projectId: scope.projectId,
          sessionId: scope.sessionId,
        ),
      ),
      fails(ConversationExportError.invalidSnapshot),
    );
    expect(
      () => capture(
        workbench(rows(1, 2)),
        bound: (
          runtimeId: scope.runtimeId,
          journalId: scope.journalId,
          actorId: 'remote-other',
          projectId: scope.projectId,
          sessionId: scope.sessionId,
        ),
      ),
      fails(ConversationExportError.invalidSnapshot),
    );
    final wrongProject = workbench(rows(1, 2));
    wrongProject['projects'] = [
      {'id': 'p2'},
    ];
    expect(
      () => capture(wrongProject),
      fails(ConversationExportError.invalidSnapshot),
    );
    final wrongSession = workbench(rows(1, 2));
    wrongSession['selectedSessionId'] = 's2';
    expect(
      () => capture(wrongSession),
      fails(ConversationExportError.invalidSnapshot),
    );
    final duplicate = workbench(rows(1, 2));
    (duplicate['sessions'] as List).add((duplicate['sessions'] as List).first);
    expect(
      () => capture(duplicate),
      fails(ConversationExportError.invalidSnapshot),
    );
  });

  test(
    'paging rejects foreign, reordered/overlap or missing/extra records',
    () async {
      final snap = capture(workbench(rows(1, 150)));
      Future<void> failWith(ExportHistoryReader reader) => expectLater(
        snap.prepare(readHistory: reader, isCurrent: (_) => true),
        fails(ConversationExportError.incomplete),
      );
      await failWith(
        (_, cursor, limit) async =>
            response('s2', cursor, limit, rows(1, 50, session: 's2'), false),
      );
      await failWith(
        (_, cursor, limit) async =>
            response('s1', cursor + 3, limit, rows(2, 51), false),
      );
      await failWith(
        (_, cursor, limit) async =>
            response('s1', cursor, limit, rows(1, 49), false),
      );
      await failWith(
        (_, cursor, limit) async =>
            response('s1', cursor, limit, rows(1, 50), true),
      );
      await failWith(
        (_, cursor, limit) async => response('s1', cursor, limit, [
          ...rows(1, 49),
          message(50, id: 'synthetic-message-51'),
        ], false),
      );
      final stillOlder = capture(workbench(rows(1, 151)));
      await expectLater(
        stillOlder.prepare(
          readHistory: (_, cursor, limit) async =>
              response('s1', cursor, limit, rows(2, 51), false),
          isCurrent: (_) => true,
        ),
        fails(ConversationExportError.incomplete),
      );
    },
  );

  test(
    'scope loss before dispatch or during await fails without partial document',
    () async {
      final snap = capture(workbench(rows(1, 150)));
      var called = false;
      await expectLater(
        snap.prepare(
          readHistory: (_, _, _) async {
            called = true;
            throw StateError('no');
          },
          isCurrent: (_) => false,
        ),
        fails(ConversationExportError.scopeChanged),
      );
      expect(called, false);
      final gate = Completer<AxisHistoryPage>();
      var current = true;
      final preparing = snap.prepare(
        readHistory: (_, _, _) => gate.future,
        isCurrent: (_) => current,
      );
      final expectation = expectLater(
        preparing,
        fails(ConversationExportError.scopeChanged),
      );
      current = false;
      gate.complete(response('s1', 153, 50, rows(1, 50), false));
      await expectation;
    },
  );

  test(
    'read errors are bounded and redacted, no retries; capture immutable',
    () async {
      final source = workbench(rows(1, 120));
      final snap = capture(source);
      (source['messages'] as List).first['body'] = 'changed after capture';
      var attempts = 0;
      await expectLater(
        snap.prepare(
          readHistory: (_, _, _) async {
            attempts++;
            throw const AxisApiError(
              500,
              'external',
              'synthetic-secret-never-expose',
            );
          },
          isCurrent: (_) => true,
        ),
        fails(ConversationExportError.readFailed),
      );
      expect(attempts, 1);
      final fake = FakeHistory(rows(1, 120));
      final document = await snap.prepare(
        readHistory: fake.read,
        isCurrent: (_) => true,
      );
      expect(document.jsonText, isNot(contains('changed after capture')));
    },
  );
}
