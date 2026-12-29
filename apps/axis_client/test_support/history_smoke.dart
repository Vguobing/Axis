import 'dart:io';

import 'package:axis_client/axis_api.dart';

void check(bool value, String message) {
  if (!value) throw StateError(message);
}

Future<void> main(List<String> args) async {
  if (args.length != 2) {
    throw ArgumentError('Pass fixture address and token file');
  }
  final api = AxisApi(args[0]);
  try {
    api.setToken(File(args[1]).readAsStringSync());
    final health = await api.health();
    check(
      (health['capabilities'] as List).contains('history-v1'),
      'capability',
    );
    final before = await api.state();
    final wb = before['workbench'] as Json;
    final session = wb['selectedSessionId'] as String;
    final latest = (wb['messages'] as List).cast<Json>();
    check(latest.length == 100, 'latest window');
    final earlier = <Json>[];
    int cursor = latest.first['seq'] as int;
    while (true) {
      final page = await api.history(session, cursor, 5);
      check(page.sessionId == session, 'exact scope');
      earlier.insertAll(0, page.messages);
      if (!page.hasMore) break;
      final next = page.nextBeforeSeq!;
      check(next < cursor, 'strict backwards cursor');
      cursor = next;
    }
    final complete = [...earlier, ...latest];
    check(complete.length == 113, 'complete fixture history');
    check(complete.map((m) => m['id']).toSet().length == 113, 'no duplicates');
    for (var i = 0; i < complete.length; i++) {
      final m = complete[i];
      check(m['sessionId'] == session, 'no cross-session');
      if (i > 0) {
        check((complete[i - 1]['seq'] as int) < (m['seq'] as int), 'sorted');
      }
    }
    try {
      await api.history('not-existing', 100, 5);
      throw StateError('unknown session accepted');
    } on AxisApiError catch (error) {
      check(error.status == 404, 'unknown session 404');
    }
    check(
      (await api.state())['sequence'] == before['sequence'],
      'read-only journal',
    );
    stdout.writeln(
      'Dart history -> Node SQLite: PASS (113 ordered, exact session, no journal mutation)',
    );
  } finally {
    api.close();
  }
}
