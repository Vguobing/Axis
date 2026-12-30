import 'package:axis_client/remote_approval_presentation.dart';
import 'package:flutter_test/flutter_test.dart';

ApprovalRecord marker({
  String id = 'action-1',
  String status = 'pending',
  Object? effects = 0,
}) => {
  'id': id,
  'sessionId': 'session-1',
  'kind': 'demo_marker',
  'status': status,
  'title': '保存本地标记 🧑‍💻',
  'description': 'Only a local record.',
  'revision': 1,
  'digest': 'a' * 64,
  'effectCount': effects,
  'createdAt': 1800000000000,
  'decidedAt': 1800000001000,
};

RemoteApprovalPresentation view(
  ApprovalRecord record, {
  bool fresh = true,
  bool unresolved = false,
  bool storageReady = true,
  bool canWrite = true,
  bool english = false,
}) => RemoteApprovalPresentation(
  record: record,
  selectedSession: 'session-1',
  fresh: fresh,
  unconfirmed: unresolved,
  storageReady: storageReady,
  canWrite: canWrite,
  english: english,
);

void main() {
  test(
    'group copy preserves original maps and stable order within each group',
    () {
      final history = marker(id: 'done', status: 'succeeded', effects: 1);
      final pending1 = marker(id: 'pending1'),
          pending2 = marker(id: 'pending2');
      final unresolved = marker(id: 'original', status: 'rejected');
      final original = [history, pending1, unresolved, pending2];
      final ordered = remoteApprovalOrder(original, {'original'});
      expect(ordered, [unresolved, pending1, pending2, history]);
      expect(identical(ordered[0], unresolved), true);
      expect(identical(ordered[3], history), true);
      expect(original, [history, pending1, unresolved, pending2]);
    },
  );

  test('exact current pending marker with integer zero only; no coercion or unverifiable binding', () {
    expect(remoteApprovalCanDecide(marker(), 'session-1'), true);
    for (final count in [null, false, '0', 0.0, -1, 1, 2]) {
      final bad = marker(effects: count);
      expect(remoteApprovalCanDecide(bad, 'session-1'), false);
      final p = view(bad);
      expect(p.decisionEnabled, false);
      expect(p.disabledReason, contains('已核实的 0'));
    }
    for (final bad in [
      {...marker()}..remove('effectCount'),
      {...marker(), 'sessionId': 'another'},
      {...marker(), 'id': '../fake'},
      {...marker(), 'revision': 0},
      {...marker(), 'revision': 9007199254740992},
      {...marker(), 'digest': 'x' * 64},
      {...marker(), 'digest': 'a' * 64 + '\n'},
      {...marker(), 'kind': 'shell_command'},
      {...marker(), 'status': 'succeeded'},
      {...marker(), 'title': 'X' * (remoteApprovalTextLimit + 1)},
      {
        ...marker(),
        'description': String.fromCharCodes([0xd800]),
      },
    ]) {
      expect(
        remoteApprovalCanDecide(bad, 'session-1'),
        false,
        reason: bad['kind'].toString(),
      );
    }
    expect(view(marker(), fresh: false).decisionEnabled, false);
    expect(view(marker(), unresolved: true).decisionEnabled, false);
    expect(view(marker(), storageReady: false).decisionEnabled, false);
    expect(view(marker(), canWrite: false).decisionEnabled, false);
  });

  test('truthful terminal count, stale and original request are distinct', () {
    final approved = view(marker(status: 'succeeded', effects: 1));
    expect(approved.confirmedResult, true);
    expect(approved.statusLabel, '已批准');
    expect(approved.resultSummary, contains('1 条本地标记'));
    final rejected = view(
      marker(status: 'rejected', effects: 0),
      english: true,
    );
    expect(rejected.confirmedResult, true);
    expect(rejected.resultSummary, contains('no marker (zero)'));
    for (final bad in [
      marker(status: 'succeeded', effects: null),
      marker(status: 'succeeded', effects: 0),
      marker(status: 'rejected', effects: 1),
      {...marker(status: 'succeeded', effects: 1), 'kind': 'unknown'},
      {...marker(status: 'succeeded', effects: 1), 'digest': 'not-a-digest'},
    ]) {
      expect(view(bad).confirmedResult, false);
      expect(view(bad).decisionEnabled, false);
      expect(view(bad).resultSummary, isNot(contains('主机已保存 1 条')));
    }
    final stale = view(marker(status: 'succeeded', effects: 1), fresh: false);
    expect(stale.confirmedResult, false);
    expect(stale.statusLabel, '状态待核实');
    expect(stale.resultSummary, contains('上次主机记录：已批准'));
    final awaiting = view(
      marker(status: 'succeeded', effects: 1),
      unresolved: true,
    );
    expect(awaiting.statusLabel, '等待确认');
    expect(awaiting.resultSummary, contains('不要重复提交或反向决定'));
    expect(awaiting.showDecisionActions, false);
  });

  test('literal untrusted text, emoji and surrogate-safe bounds; full valid digest untouched', () {
    const legitimate = '中文🧑‍💻😁';
    expect(remoteApprovalDisplayText(legitimate), legitimate);
    expect(remoteApprovalDisplayText('A😁B', limit: 2), 'A…');
    expect(remoteApprovalDisplayText('A😁B', limit: 3), 'A😁…');
    final controlText =
        'A${String.fromCharCode(0x202e)}B${String.fromCharCode(0)}C';
    final slash = String.fromCharCode(0x5c);
    expect(
      remoteApprovalDisplayText(controlText),
      'A${slash}u202eB${slash}u0000C',
    );
    expect(
      remoteApprovalDisplayText('https://example.invalid <script>')[0],
      'h',
    );
    final p = view(marker());
    expect(p.rawDigest, 'a' * 64);
    expect(p.rawTarget, 'action-1');
    expect(p.rawRevision, '1');
    expect(p.rawSession, 'session-1');
    expect(view({...marker(), 'decidedAt': -1}).decidedLabel, '未知');
    expect(view({...marker(), 'decidedAt': 1}).decidedLabel, '未知');
    expect(
      view({...marker(), 'decidedAt': 9007199254740991}).decidedLabel,
      '未知',
    );
  });
}
