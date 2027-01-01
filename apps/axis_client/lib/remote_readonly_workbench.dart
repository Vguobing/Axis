// V2 native-authenticated workspace projection. No token, authority, writes,
// request recovery, network access or implicit session switching in Dart.
import 'package:material_ui/material_ui.dart';

import 'axis_api.dart' show AxisHistoryPage, Json;
import 'remote_approval_presentation.dart' show remoteApprovalDisplayText;

const _max = 9007199254740991;
bool _time(Object? value) => value is int && value >= 0 && value <= _max;
Never _denied() => throw const FormatException('Invalid read-only workbench');

// StandardMessageCodec gives recursively dynamic maps. Rebuild only the
// fields allowed by the exact native envelope, bounded by depth/size.
Object? _normalize(Object? raw, [int depth = 0]) {
  if (depth > 12) _denied();
  if (raw == null || raw is bool || raw is int || raw is String) return raw;
  if (raw is List && raw.length <= 200) {
    return raw.map((v) => _normalize(v, depth + 1)).toList(growable: false);
  }
  if (raw is Map && raw.length <= 32 && raw.keys.every((k) => k is String)) {
    return <String, dynamic>{
      for (final e in raw.entries)
        e.key as String: _normalize(e.value, depth + 1),
    };
  }
  _denied();
}

Json _object(Object? raw, Set<String> keys) {
  if (raw is! Json ||
      raw.length != keys.length ||
      !raw.keys.every(keys.contains)) {
    _denied();
  }
  return raw;
}

List<Json> _rows(Object? value, int max) {
  if (value is! List || value.length > max || value.any((v) => v is! Json)) {
    _denied();
  }
  return value.cast<Json>();
}

bool _text(Object? value, int max) =>
    value is String && value.isNotEmpty && value.length <= max;
String _visible(Object? value, {int limit = 2000}) =>
    remoteApprovalDisplayText(value, limit: limit);

final class RemoteReadonlySession {
  const RemoteReadonlySession(
    this.id,
    this.project,
    this.title,
    this.messageCount,
    this.pendingCount,
  );
  final String id, project, title;
  final int messageCount, pendingCount;
}

final class RemoteReadonlyWorkbenchState {
  const RemoteReadonlyWorkbenchState._({
    required this.sessions,
    required this.selected,
    required this.messages,
    required this.actions,
    required this.sequence,
    required this.serverTime,
    required this.hasOlder,
    required this.cursor,
  });
  final List<RemoteReadonlySession> sessions;
  final String? selected;
  final List<Json> messages, actions;
  final int sequence, serverTime;
  final bool hasOlder;
  final int? cursor;

  factory RemoteReadonlyWorkbenchState.parse(
    Object? raw, {
    required String actor,
    required String? requested,
    RemoteReadonlyWorkbenchState? prior,
  }) {
    final d = _object(_normalize(raw), {
      'device',
      'sessions',
      'actions',
      'events',
      'sequence',
      'serverTime',
      'workbench',
    });
    if (!_time(d['sequence']) || !_time(d['serverTime'])) _denied();
    final sequence = d['sequence'] as int, serverTime = d['serverTime'] as int;
    if (prior != null &&
        (sequence < prior.sequence || serverTime < prior.serverTime)) {
      _denied();
    }
    final device = _object(d['device'], {'id', 'role', 'name'});
    if (device['id'] != actor ||
        device['role'] != 'approver' ||
        !_text(device['name'], 64)) {
      _denied();
    }
    // Existing script-mode host is the only source currently admitted by
    // native V2. Don't infer a real AI inference capability from messages.
    _rows(d['sessions'], 100);
    _rows(d['actions'], 200);
    final events = _rows(d['events'], 200);
    int last = 0;
    for (final e in events) {
      if (!AxisHistoryPage.validSeq(e['seq']) ||
          (e['seq'] as int) <= last ||
          (e['seq'] as int) > sequence) {
        _denied();
      }
      last = e['seq'] as int;
    }
    if (last != sequence) _denied();
    final w = _object(d['workbench'], {
      'mode',
      'modelCalls',
      'projects',
      'sessions',
      'selectedSessionId',
      'messages',
      'actions',
    });
    if (w['mode'] != 'scripted-demo' ||
        w['modelCalls'] is! int ||
        w['modelCalls'] != 0) {
      _denied();
    }
    final projects = <String, String>{};
    for (final raw in _rows(w['projects'], 50)) {
      final p = _object(raw, {'id', 'name', 'createdAt'});
      if (!AxisHistoryPage.validId(p['id']) ||
          !_text(p['name'], 128) ||
          !_time(p['createdAt']) ||
          projects.containsKey(p['id'])) {
        _denied();
      }
      projects[p['id'] as String] = p['name'] as String;
    }
    final sessions = <RemoteReadonlySession>[], ids = <String>{};
    for (final raw in _rows(w['sessions'], 100)) {
      final s = _object(raw, {
        'id',
        'projectId',
        'title',
        'updatedAt',
        'messageCount',
        'pendingCount',
      });
      if (!AxisHistoryPage.validId(s['id']) ||
          !projects.containsKey(s['projectId']) ||
          !_text(s['title'], 128) ||
          !_time(s['updatedAt']) ||
          !_time(s['messageCount']) ||
          !_time(s['pendingCount']) ||
          !ids.add(s['id'] as String)) {
        _denied();
      }
      sessions.add(
        RemoteReadonlySession(
          s['id'] as String,
          projects[s['projectId']]!,
          s['title'] as String,
          s['messageCount'] as int,
          s['pendingCount'] as int,
        ),
      );
    }
    final selected = w['selectedSessionId'];
    if (requested != null && selected != requested ||
        (selected == null ? ids.isNotEmpty : !ids.contains(selected))) {
      _denied();
    }
    final List<Json> messages;
    final List<Json> actions;
    int count = 0;
    if (selected == null) {
      messages = _rows(w['messages'], 0);
      actions = _rows(w['actions'], 0);
    } else {
      final sid = selected as String;
      messages = AxisHistoryPage.validateMessages(w['messages'], sid, 100);
      count = sessions.firstWhere((s) => s.id == sid).messageCount;
      if (count < messages.length || count > 0 && messages.isEmpty) _denied();
      final actionIds = <String>{};
      actions = _rows(w['actions'], 50);
      for (final a in actions) {
        _object(a, {
          'id',
          'sessionId',
          'kind',
          'title',
          'description',
          'revision',
          'digest',
          'status',
          'createdAt',
          'decidedAt',
          'decidedBy',
          'effectCount',
        });
        if (!AxisHistoryPage.validId(a['id']) ||
            a['sessionId'] != sid ||
            !actionIds.add(a['id'] as String) ||
            !_text(a['title'], 8192) ||
            a['description'] is! String ||
            (a['description'] as String).length > 8192 ||
            !['pending', 'succeeded', 'rejected'].contains(a['status']) ||
            !_time(a['effectCount'])) {
          _denied();
        }
      }
    }
    final older = messages.isNotEmpty && count > messages.length;
    return RemoteReadonlyWorkbenchState._(
      sessions: List.unmodifiable(sessions),
      selected: selected as String?,
      messages: List.unmodifiable(messages),
      actions: List.unmodifiable(actions),
      sequence: sequence,
      serverTime: serverTime,
      hasOlder: older,
      cursor: older ? messages.first['seq'] as int : null,
    );
  }
  RemoteReadonlyWorkbenchState prependHistory(
    Object? raw, {
    required String sessionId,
    required int beforeSeq,
    required int limit,
  }) {
    if (selected != sessionId ||
        !hasOlder ||
        cursor != beforeSeq ||
        messages.length >= 300) {
      _denied();
    }
    final normalized = _normalize(raw);
    if (normalized is! Json) _denied();
    final page = AxisHistoryPage.parse(normalized, sessionId, beforeSeq, limit);
    final ids = messages.map((m) => m['id']).toSet();
    if (page.messages.any((m) => ids.contains(m['id'])) ||
        page.messages.length + messages.length > 300) {
      _denied();
    }
    return RemoteReadonlyWorkbenchState._(
      sessions: sessions,
      selected: selected,
      messages: List.unmodifiable([...page.messages, ...messages]),
      actions: actions,
      sequence: sequence,
      serverTime: serverTime,
      hasOlder: page.hasMore,
      cursor: page.nextBeforeSeq,
    );
  }
}

class RemoteReadonlyWorkbenchView extends StatelessWidget {
  const RemoteReadonlyWorkbenchView({
    super.key,
    required this.english,
    required this.state,
    required this.busy,
    required this.onSession,
    required this.onRefresh,
    required this.onOlder,
  });
  final bool english, busy;
  final RemoteReadonlyWorkbenchState state;
  final ValueChanged<String> onSession;
  final VoidCallback onRefresh, onOlder;
  String tr(String zh, String en) => english ? en : zh;
  String _actionLabel(Json a) {
    final status = a['status'], effects = a['effectCount'];
    if (status == 'pending' && effects == 0) return tr('等待处理', 'Pending');
    if (a['kind'] == 'demo_marker' && status == 'succeeded' && effects == 1) {
      return tr('已批准 · 已记录', 'Approved · recorded');
    }
    if (status == 'rejected' && effects == 0) return tr('已拒绝', 'Rejected');
    return tr('结果待核对', 'Outcome unverified');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                tr('远程工作台 · 只读', 'Remote workbench · read only'),
                style: theme.textTheme.titleLarge,
              ),
            ),
            IconButton(
              key: const ValueKey('v2-workbench-refresh'),
              tooltip: tr('刷新', 'Refresh'),
              onPressed: busy ? null : onRefresh,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        Text(
          tr(
            '查看主机现有记录。当前主机未接入真实模型；本入口不发送消息或审批。',
            'View existing host records. No real model is connected on this host; this entry does not send messages or approve actions.',
          ),
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 16),
        if (state.sessions.isEmpty)
          Text(tr('暂无会话', 'No sessions'))
        else ...[
          Text(
            tr('项目与会话', 'Project and session'),
            style: theme.textTheme.labelLarge,
          ),
          DropdownButton<String>(
            key: const ValueKey('v2-workbench-session'),
            isExpanded: true,
            value: state.selected,
            onChanged: busy
                ? null
                : (v) {
                    if (v != null && v != state.selected) onSession(v);
                  },
            items: [
              for (final s in state.sessions)
                DropdownMenuItem(
                  value: s.id,
                  child: Text(
                    '${_visible(s.project, limit: 128)} · ${_visible(s.title, limit: 128)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Text(
                  tr(
                    '消息 · ${state.messages.length} 条已读取',
                    'Messages · ${state.messages.length} loaded',
                  ),
                  style: theme.textTheme.titleMedium,
                ),
              ),
              if (state.hasOlder && state.messages.length < 300)
                TextButton(
                  key: const ValueKey('v2-workbench-older'),
                  onPressed: busy ? null : onOlder,
                  child: Text(tr('更早记录', 'Older')),
                ),
            ],
          ),
          if (state.hasOlder && state.messages.length >= 300)
            Text(
              tr(
                '已达本次浏览上限，可在桌面查看完整历史。',
                'This view is at its page limit. See full history on the desktop.',
              ),
              style: theme.textTheme.bodySmall,
            ),
          if (state.messages.isEmpty) Text(tr('暂无消息', 'No messages')),
          for (final m in state.messages)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(switch (m['role']) {
                    'user' => tr('你', 'You'),
                    'assistant' => tr('助手记录', 'Assistant record'),
                    _ => tr('系统', 'System'),
                  }, style: theme.textTheme.labelMedium),
                  const SizedBox(height: 4),
                  SelectableText(
                    _visible(m['body']),
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          const Divider(height: 28),
          Text(
            tr('审批记录', 'Approval records'),
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (state.actions.isEmpty) Text(tr('暂无审批', 'No approvals')),
          for (final a in state.actions)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _visible(a['title'], limit: 128),
                    style: theme.textTheme.titleSmall,
                  ),
                  Text(_actionLabel(a), style: theme.textTheme.labelMedium),
                  if ((a['description'] as String).isNotEmpty)
                    Text(
                      _visible(a['description'], limit: 512),
                      style: theme.textTheme.bodySmall,
                    ),
                ],
              ),
            ),
        ],
      ],
    );
  }
}
