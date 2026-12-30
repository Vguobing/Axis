// Actual local AxisApi over isolated signed journal identity fixture. No app.
import 'dart:convert';
import 'dart:io';

import 'package:axis_client/axis_api.dart';

void check(bool ok) {
  if (!ok) throw StateError('fixture check');
}

Future<void> main(List<String> args) async {
  AxisApi? api;
  try {
    check(args.length == 1);
    final config = jsonDecode(File(args.single).readAsStringSync()) as Json;
    final session = config['sessionId'] as String;
    final token = config['localToken'] as String;
    final expected = (config['expected'] as List).cast<Json>();
    final address = config['local'] as String;
    final client = AxisApi(address);
    api = client;
    final health = await client.health();
    await client.verifyAdminHost(token, health);
    check(client.verifiedJournalId == config['journalId']);
    client.setToken(token);
    final state = await client.stateFor(session);
    final wb = state['workbench'] as Json;
    check(state['sequence'] == config['eventSequence']);
    check(wb['selectedSessionId'] == session && wb['modelCalls'] == 0);
    check(
      (wb['projects'] as List).length == 1 &&
          (wb['sessions'] as List).length == 1,
    );
    final latest = AxisHistoryPage.validateMessages(
      wb['messages'],
      session,
      100,
    );
    check(latest.length == 100);
    int cursor = latest.first['seq'] as int;
    final earlier = <Json>[];
    while (true) {
      final p = await client.history(session, cursor, 5);
      earlier.insertAll(0, p.messages);
      if (!p.hasMore) break;
      check(p.nextBeforeSeq! < cursor);
      cursor = p.nextBeforeSeq!;
    }
    final rows = [...earlier, ...latest];
    check(rows.length == expected.length);
    for (var i = 0; i < rows.length; i++) {
      check(
        rows[i]['id'] == expected[i]['id'] &&
            rows[i]['seq'] == expected[i]['seq'] &&
            rows[i]['body'] == expected[i]['body'],
      );
    }
    check(rows.map((m) => m['seq']).toSet().length == rows.length);
    try {
      await client.history('foreign-session', 10, 5);
      throw StateError('unexpected scope');
    } on AxisApiError catch (e) {
      check(e.status == 404);
    }
    check((await client.stateFor(session))['sequence'] == state['sequence']);
    client.close();
    api = null;
    final rejected = AxisApi(address);
    try {
      try {
        await rejected.verifyAdminHost(config['wrongToken'] as String, health);
        throw StateError('wrong proof accepted');
      } on AxisApiError catch (e) {
        check(e.status == 403);
      }
    } finally {
      rejected.close();
    }
    stdout.writeln('PASS actual AxisApi native publication history fixture');
  } catch (_) {
    stderr.writeln('FAIL local history fixture');
    exitCode = 1;
  } finally {
    api?.close();
  }
}
