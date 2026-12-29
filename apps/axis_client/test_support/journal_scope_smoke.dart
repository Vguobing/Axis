import 'dart:io';

import 'package:axis_client/axis_api.dart';

Future<void> main() async {
  final token = Platform.environment['AXIS_QA_LOCAL_TOKEN']!;
  final endpoint = Platform.environment['AXIS_QA_REAL_HOST']!;
  final original = AxisApi(endpoint);
  final fresh = AxisApi(endpoint);
  try {
    await original.verifyAdminHost(token, await original.health());
    original.setToken(token);
    final runtime = original.verifiedRuntimeId,
        journal = original.verifiedJournalId;
    if (runtime == null || journal == null) {
      throw StateError('Journal proof missing');
    }
    await original.state();
    stdout.writeln('QA_READY_TO_REPLACE_JOURNAL');
    await stdin.first;
    try {
      await original.state();
      throw StateError('Wrong journal accepted');
    } on AxisApiError catch (e) {
      if (e.code != 'journal_mismatch') rethrow;
    }
    if (original.verifiedJournalId != journal) {
      throw StateError('Pinned journal changed');
    }
    await fresh.verifyAdminHost(token, await fresh.health());
    fresh.setToken(token);
    if (fresh.verifiedRuntimeId != runtime ||
        fresh.verifiedJournalId == journal ||
        fresh.verifiedJournalId == null) {
      throw StateError('Replacement scope not differentiated');
    }
    await fresh.state();
    stdout.writeln(
      'Pinned journal mismatch rejected before bearer; fresh connection distinguished same-token replacement',
    );
  } finally {
    original.close();
    fresh.close();
  }
}
