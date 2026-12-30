// Phone approval presentation only. No session, transport, persistence, or
// mutation. The caller keeps authoritative records and original bindings.
import 'approval_presentation.dart';

typedef ApprovalRecord = Map<String, dynamic>;

const remoteApprovalTextLimit = 8192;
const _maxSafeInt = 9007199254740991;
const _maxDate = 8640000000000000;

bool _exact(RegExp pattern, Object? value) =>
    value is String && pattern.matchAsPrefix(value)?.end == value.length;
bool _id(Object? value) => _exact(RegExp(r'[a-zA-Z0-9-]{1,128}'), value);
bool _revision(Object? value) =>
    value is int && value > 0 && value <= _maxSafeInt;
bool _digest(Object? value) => _exact(RegExp(r'[0-9a-f]{64}'), value);
bool _textReviewable(Object? value) {
  if (value is! String || value.length > remoteApprovalTextLimit) return false;
  final units = value.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final c = units[i];
    if (c >= 0xd800 && c <= 0xdbff) {
      if (++i >= units.length || units[i] < 0xdc00 || units[i] > 0xdfff) {
        return false;
      }
    } else if (c >= 0xdc00 && c <= 0xdfff) {
      return false;
    }
  }
  return true;
}

bool remoteApprovalBindingReviewable(ApprovalRecord a, String? selected) =>
    _id(a['id']) &&
    _id(selected) &&
    a['sessionId'] == selected &&
    _revision(a['revision']) &&
    _digest(a['digest']) &&
    _textReviewable(a['title']) &&
    _textReviewable(a['description']);

// Stricter than the old pending gate: the current known marker must have
// exactly zero effects before any decision or exact original retry.
bool remoteApprovalCanDecide(ApprovalRecord a, String? selected) =>
    remoteApprovalBindingReviewable(a, selected) &&
    a['kind'] == 'demo_marker' &&
    a['status'] == 'pending' &&
    a['effectCount'] is int &&
    a['effectCount'] == 0;

enum RemoteApprovalGroup { original, pending, history }

RemoteApprovalGroup remoteApprovalGroup(
  ApprovalRecord a,
  Set<String> unresolvedIds,
) => unresolvedIds.contains(a['id'])
    ? RemoteApprovalGroup.original
    : a['status'] == 'pending'
    ? RemoteApprovalGroup.pending
    : RemoteApprovalGroup.history;

// Stable grouping in a new list only. Original maps, request order within a
// group, IDs/digests and the authoritative snapshot are never rewritten.
List<ApprovalRecord> remoteApprovalOrder(
  Iterable<ApprovalRecord> actions,
  Set<String> unresolvedIds,
) {
  final source = actions.toList(growable: false);
  return [
    for (final group in RemoteApprovalGroup.values)
      for (final action in source)
        if (remoteApprovalGroup(action, unresolvedIds) == group) action,
  ];
}

// Untrusted host text is always literal, never an instruction, HTML, or link.
// Make invisible/bidi controls inspectable without changing the raw record.
// A bounded summary can be abbreviated; a reviewable full field is not.
String remoteApprovalDisplayText(
  Object? raw, {
  int limit = remoteApprovalTextLimit,
}) {
  if (raw is! String) return '—';
  final chars = raw.runes;
  final out = StringBuffer();
  var count = 0;
  for (final r in chars) {
    final units = r > 0xffff ? 2 : 1;
    if (count + units > limit) {
      out.write('…');
      break;
    }
    count += units;
    final control =
        (r < 0x20 && r != 0x0a) ||
        (r >= 0x7f && r <= 0x9f) ||
        r == 0x061c ||
        (r == 0x200b || r == 0x200e || r == 0x200f) ||
        (r >= 0x202a && r <= 0x202e) ||
        (r >= 0x2060 && r <= 0x206f) ||
        r == 0xfeff;
    if (control) {
      out.writeCharCode(0x5c);
      out.write('u${r.toRadixString(16).padLeft(4, '0')}');
    } else {
      out.writeCharCode(r);
    }
  }
  return out.toString();
}

final class RemoteApprovalPresentation {
  const RemoteApprovalPresentation({
    required this.record,
    required this.selectedSession,
    required this.fresh,
    required this.unconfirmed,
    required this.storageReady,
    required this.canWrite,
    required this.english,
  });

  final ApprovalRecord record;
  final String? selectedSession;
  final bool fresh, unconfirmed, storageReady, canWrite, english;
  String tr(String zh, String en) => english ? en : zh;

  bool get marker => record['kind'] == 'demo_marker';
  bool get pending => record['status'] == 'pending';
  bool get bindingReviewable =>
      remoteApprovalBindingReviewable(record, selectedSession);
  bool get fullTextReviewable =>
      _textReviewable(record['title']) &&
      _textReviewable(record['description']);
  bool get locallyReviewable =>
      remoteApprovalCanDecide(record, selectedSession);
  bool get decisionEnabled =>
      fresh && !unconfirmed && storageReady && canWrite && locallyReviewable;
  bool get showDecisionActions => pending && !unconfirmed;
  int? get observedEffectCount {
    final value = record['effectCount'];
    return value is int && value >= 0 && value <= _maxSafeInt ? value : null;
  }

  bool get confirmedResult =>
      fresh &&
      !unconfirmed &&
      marker &&
      bindingReviewable &&
      ((record['status'] == 'succeeded' && observedEffectCount == 1) ||
          (record['status'] == 'rejected' && observedEffectCount == 0));
  bool get successfulResult =>
      confirmedResult && record['status'] == 'succeeded';

  String get summaryTitle => remoteApprovalDisplayText(
    approvalTitleForDisplay(record, english),
    limit: 160,
  );
  String get rawTitle => remoteApprovalDisplayText(record['title']);
  String get rawDescription => remoteApprovalDisplayText(record['description']);
  String get rawKind => remoteApprovalDisplayText(record['kind']);
  String get rawTarget => remoteApprovalDisplayText(record['id']);
  String get rawSession => remoteApprovalDisplayText(record['sessionId']);
  String get rawRevision => record['revision'] is int
      ? (record['revision'] as int).toString()
      : remoteApprovalDisplayText(record['revision']);
  String get rawDigest => remoteApprovalDisplayText(record['digest']);
  String get countLabel =>
      observedEffectCount?.toString() ?? tr('未知', 'Unknown');

  String get reportedStatus => switch (record['status']) {
    'pending' => tr('待审批', 'Needs approval'),
    'succeeded' => tr('已批准', 'Approved'),
    'rejected' => tr('已拒绝', 'Rejected'),
    _ => tr('状态未知', 'Unknown'),
  };

  String get statusLabel {
    if (unconfirmed) return tr('等待确认', 'Awaiting confirmation');
    if (!fresh) return tr('状态待核实', 'State unconfirmed');
    if (!marker ||
        !bindingReviewable ||
        (pending && observedEffectCount != 0)) {
      return tr('证据待核实', 'Evidence unconfirmed');
    }
    if (!pending && !confirmedResult) {
      return tr('结果待核实', 'Result unconfirmed');
    }
    return reportedStatus;
  }

  String get operationScope => marker
      ? tr(
          '仅涉及这一条 SQLite 数据库标记，不操作文件、不运行命令、不调用 AI 或外部服务。',
          'Only this SQLite marker record. No file changes, commands, AI calls or external services.',
        )
      : tr(
          '当前手机客户端不支持此操作类型，不能提交决定。',
          'This operation type is unsupported by the phone client; no decision can be submitted.',
        );

  String get decisionEffect => tr(
    '批准：保存 1 条本地标记。拒绝：不保存标记（0 次）。',
    'Approve: save one local marker. Reject: save none (zero).',
  );

  String effectOfChoice(String choice) => choice == 'approve'
      ? tr(
          '批准后：主机仅保存 1 条本地数据库标记。',
          'Approve: Mac will record exactly one local database marker.',
        )
      : tr('拒绝后：主机不保存标记（0 次）。', 'Reject: Mac will save no marker (zero).');

  String get resultSummary {
    if (unconfirmed) {
      return tr(
        '本机原决定待核实。主机上次记录：$reportedStatus。先查询原请求，不要重复提交或反向决定。',
        'Original decision unconfirmed. Last host record: $reportedStatus. Look up the original; do not repeat or reverse it.',
      );
    }
    if (!fresh) {
      return tr(
        '上次主机记录：$reportedStatus。当前未核实，请刷新。',
        'Last host record: $reportedStatus. Current state unverified; refresh.',
      );
    }
    if (!marker) {
      return tr(
        '主机记录：$reportedStatus。$operationScope',
        'Host reports: $reportedStatus. $operationScope',
      );
    }
    if (pending) {
      return locallyReviewable ? decisionEffect : disabledReason;
    }
    if (confirmedResult) {
      return successfulResult
          ? tr('主机已保存 1 条本地标记。', 'Mac recorded one local marker.')
          : tr('主机未保存标记（0 次）。', 'Mac recorded no marker (zero).');
    }
    return tr(
      '主机记录：$reportedStatus。效果次数或绑定证据未核实。',
      'Host reports: $reportedStatus. Effect count or binding evidence is unverified.',
    );
  }

  String get disabledReason {
    if (unconfirmed) {
      return tr('先查询本机原请求。', 'Look up the original request first.');
    }
    if (!fresh) return tr('当前状态待核实，请刷新。', 'Current state unverified; refresh.');
    if (!marker) return operationScope;
    if (!fullTextReviewable) {
      return tr(
        '主机文字缺失、格式无效或过长，无法完整审查；不能批准或拒绝。',
        'Host text is missing, malformed or too long to review completely; no decision allowed.',
      );
    }
    if (!bindingReviewable) {
      return tr(
        '目标、会话、版本或校验值不完整；请刷新。',
        'Target, conversation, revision or digest is invalid; refresh.',
      );
    }
    if (pending && observedEffectCount != 0) {
      return tr(
        '待审批请求的效果次数不是已核实的 0；请刷新。',
        'The pending action lacks a verified zero effect count; refresh.',
      );
    }
    if (!storageReady) {
      return tr('恢复记录未核实，暂时只读。', 'Recovery records unverified; read-only.');
    }
    return tr(
      '当前不可提交决定，请先处理原请求或等待操作结束。',
      'Decision unavailable; resolve original requests or wait for the operation.',
    );
  }

  String timeLabel(Object? raw) {
    if (raw is! int || raw < 1 || raw > _maxDate) return tr('未知', 'Unknown');
    final time = DateTime.fromMillisecondsSinceEpoch(raw);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${time.year}-${two(time.month)}-${two(time.day)} ${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  String get createdLabel => timeLabel(record['createdAt']);
  String get decidedLabel {
    final created = record['createdAt'], decided = record['decidedAt'];
    if (created is int && decided is int && decided < created) {
      return tr('未知', 'Unknown');
    }
    return timeLabel(decided);
  }
}
