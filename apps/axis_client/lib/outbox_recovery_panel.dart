import 'package:material_ui/material_ui.dart';

import 'outbox.dart';

typedef OutboxRetry = Future<void> Function(OutboxEntry entry, String? payload);

// This panel deliberately has no discard or automatic replay path. Only a
// fresh exact-binding recovery lookup can enable an explicit retry. The
// controller must check the authenticated scope again before any submission.
class OutboxRecoveryPanel extends StatefulWidget {
  const OutboxRecoveryPanel({
    super.key,
    required this.entries,
    required this.english,
    required this.busy,
    required this.onRefresh,
    required this.onRetry,
    this.scope,
    this.retryableRequestIds = const {},
    this.notice = '',
    this.compactWhenEmpty = false,
  });

  final List<OutboxEntry> entries;
  final bool english, busy;
  // Desktop status stays visible without allocating the restored-request
  // surface when no current-journal restored rows can be presented.
  final bool compactWhenEmpty;
  final OutboxScope? scope;
  final Set<String> retryableRequestIds;
  final String notice;
  final VoidCallback onRefresh;
  final OutboxRetry onRetry;

  @override
  State<OutboxRecoveryPanel> createState() => _OutboxRecoveryPanelState();
}

class _OutboxRecoveryPanelState extends State<OutboxRecoveryPanel> {
  bool _working = false;
  bool _retryError = false;
  bool _detailsExpanded = false;
  final _compactTextScroll = ScrollController();

  @override
  void dispose() {
    _compactTextScroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant OutboxRecoveryPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.entries.isNotEmpty || !widget.compactWhenEmpty) {
      _detailsExpanded = false;
    }
    if (oldWidget.notice != widget.notice && _compactTextScroll.hasClients) {
      // A newly reported failure must not land below a user's old scroll.
      final currentNotice = widget.notice;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            widget.notice == currentNotice &&
            _compactTextScroll.hasClients) {
          _compactTextScroll.jumpTo(0);
        }
      });
    }
  }

  String tr(String zh, String en) => widget.english ? en : zh;
  ColorScheme get colors => Theme.of(context).colorScheme;
  TextTheme get type => Theme.of(context).textTheme;

  // Defense in depth: never offer replay for mixed scope or duplicate IDs
  // (even if a caller supplied an incorrectly filtered list).
  bool get _coherent {
    final scope = widget.scope;
    if (scope == null || widget.entries.isEmpty) return false;
    final ids = <String>{};
    return widget.entries.every(
      (entry) => entry.scope == scope && ids.add(entry.requestId),
    );
  }

  bool _canRetry(OutboxEntry entry) =>
      !widget.busy &&
      _coherent &&
      widget.entries.contains(entry) &&
      widget.retryableRequestIds.contains(entry.requestId) &&
      (entry.kind != OutboxKind.demoApproval ||
          entry.matchesPayload('demo_marker'));

  Future<void> _askRetry(OutboxEntry entry) async {
    if (_working || !_canRetry(entry)) return;
    setState(() {
      _working = true;
      _retryError = false;
    });
    try {
      final confirmation = await showDialog<_RetryConfirmation>(
        context: context,
        builder: (_) => _RetryDialog(entry: entry, english: widget.english),
      );
      // During the dialog the host, status or retained entry may have
      // changed. Refuse to call the controller on stale confirmation.
      if (!mounted || confirmation == null || !_canRetry(entry)) return;
      final payload = confirmation.payload;
      if (entry.kind.requiresText) {
        if (payload == null ||
            payload.isEmpty ||
            !entry.matchesPayload(payload)) {
          return;
        }
      } else if (payload != null) {
        return;
      }
      await widget.onRetry(entry, payload);
    } catch (_) {
      if (mounted) setState(() => _retryError = true);
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Widget _entryTile(OutboxEntry entry) {
    final available = _canRetry(entry);
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        border: Border.all(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                entry.kind == OutboxKind.decision ? Icons.rule : Icons.history,
                size: 20,
                color: colors.primary,
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _kindLabel(entry.kind, widget.english),
                      style: type.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _bindingLabel(entry, widget.english),
                      style: type.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            available
                ? tr('待确认原请求', 'Awaiting original request confirmation')
                : tr('暂无法核实，请刷新', 'Cannot verify yet. Refresh.'),
            style: type.labelMedium?.copyWith(
              color: available ? colors.primary : colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 9),
          Align(
            alignment: Alignment.centerRight,
            child: OutlinedButton.icon(
              key: ValueKey('outbox-retry-${entry.requestId}'),
              onPressed: available && !_working ? () => _askRetry(entry) : null,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(tr('核对并重试', 'Verify and retry')),
            ),
          ),
        ],
      ),
    );
  }

  Widget _explanation() => Text(
    tr(
      '只保存请求的绑定与校验摘要，不保存原文或凭据。请先刷新核实主机记录；只有确认原请求后才能使用同一请求编号重试，绝不会自动重发或丢弃未知请求。',
      'Only request metadata and a verification digest were retained, never original text or credentials. Refresh to check the host record. Retry requires your confirmation and reuses the same request ID. Unknown requests are never replayed or discarded automatically.',
    ),
    style: type.bodyMedium?.copyWith(
      height: 1.5,
      color: colors.onSurfaceVariant,
    ),
  );

  String get _retryErrorText => tr(
    '未能确认请求结果。记录仍保留，请刷新核实。',
    'Could not confirm the request. Its record is retained; refresh to verify.',
  );

  Widget _refresh({bool shortLabel = false}) {
    final label = tr('刷新主机记录', 'Refresh host record');
    final button = FilledButton.icon(
      key: const ValueKey('outbox-refresh'),
      onPressed: widget.busy || _working ? null : widget.onRefresh,
      icon: const Icon(Icons.sync, size: 18),
      label: Text(shortLabel ? tr('刷新', 'Refresh') : label),
    );
    return shortLabel ? Tooltip(message: label, child: button) : button;
  }

  // A missing row does not mean that the durable store is empty or verified.
  // Always surface the supplied warning (including storage errors) and refresh
  // action. Only the explanatory boilerplate is initially collapsed.
  Widget _compactStatus() => DecoratedBox(
    decoration: BoxDecoration(
      color: colors.surfaceContainerLow,
      border: Border(bottom: BorderSide(color: colors.outlineVariant)),
    ),
    child: Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1120),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: LayoutBuilder(
            builder: (context, limits) {
              final status = Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.pending_actions, size: 20, color: colors.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      [
                        if (widget.notice.isNotEmpty) widget.notice,
                        if (_retryError) _retryErrorText,
                        if (widget.notice.isEmpty && !_retryError)
                          tr(
                            '恢复状态尚待核实，请刷新主机记录。',
                            'Recovery status is not verified; refresh the host record.',
                          ),
                      ].join('\n'),
                      style: type.bodySmall?.copyWith(
                        color: widget.notice.isNotEmpty || _retryError
                            ? colors.error
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              );
              final details = IconButton(
                tooltip: _detailsExpanded
                    ? tr('收起恢复说明', 'Collapse recovery details')
                    : tr('查看恢复说明', 'Show recovery details'),
                onPressed: () =>
                    setState(() => _detailsExpanded = !_detailsExpanded),
                icon: Icon(
                  _detailsExpanded ? Icons.expand_less : Icons.info_outline,
                  size: 20,
                ),
              );
              final explanation = [
                if (_detailsExpanded) ...[
                  const SizedBox(height: 8),
                  _explanation(),
                ],
              ];
              if (limits.maxWidth >= 620) {
                return SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Expanded(child: status),
                          const SizedBox(width: 8),
                          details,
                          _refresh(),
                        ],
                      ),
                      ...explanation,
                    ],
                  ),
                );
              }
              final text = Scrollbar(
                controller: _compactTextScroll,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: _compactTextScroll,
                  primary: false,
                  child: Padding(
                    // Leave a narrow gutter so the thumb cannot cover text.
                    padding: const EdgeInsets.only(right: 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [status, ...explanation],
                    ),
                  ),
                ),
              );
              final actions = Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  details,
                  _refresh(shortLabel: limits.maxWidth < 400),
                ],
              );
              // At narrow widths keep the safety actions anchored even if
              // long translations/large text require the message to scroll.
              // For extremely short windows or extreme type scaling, allow
              // the entire status section to scroll without an overflow.
              final actionRoom =
                  MediaQuery.textScalerOf(context).scale(72) + 48;
              if (limits.maxHeight >= actionRoom) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Flexible(child: text),
                    actions,
                  ],
                );
              }
              return SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [status, ...explanation, actions],
                ),
              );
            },
          ),
        ),
      ),
    ),
  );

  Widget _fullRecovery() => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 680),
      child: ListView(
        padding: const EdgeInsets.all(20),
        shrinkWrap: true,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.pending_actions, size: 26, color: colors.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  tr('恢复未确认请求', 'Recover unconfirmed requests'),
                  style: type.titleLarge?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _explanation(),
          const SizedBox(height: 12),
          if (widget.notice.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                widget.notice,
                style: type.bodySmall?.copyWith(color: colors.error),
              ),
            ),
          if (_retryError)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                _retryErrorText,
                style: type.bodySmall?.copyWith(color: colors.error),
              ),
            ),
          if (widget.entries.isNotEmpty && !_coherent)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                tr(
                  '当前记录的主机绑定暂未通过核实，已禁止重试。请刷新或检查连接。',
                  'The retained request scope is not verified. Retry is disabled. Refresh or check the connection.',
                ),
                style: type.bodySmall?.copyWith(color: colors.error),
              ),
            ),
          Align(alignment: Alignment.centerLeft, child: _refresh()),
          const SizedBox(height: 16),
          for (final entry in widget.entries) ...[
            _entryTile(entry),
            const SizedBox(height: 10),
          ],
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) =>
      widget.compactWhenEmpty && widget.entries.isEmpty
      ? _compactStatus()
      : _fullRecovery();
}

String _kindLabel(OutboxKind kind, bool english) => switch (kind) {
  OutboxKind.project => english ? 'Create project' : '新建项目',
  OutboxKind.session => english ? 'Create conversation' : '新建会话',
  OutboxKind.message => english ? 'Send message' : '发送消息',
  OutboxKind.demoApproval => english ? 'Create approval' : '创建审批',
  OutboxKind.decision => english ? 'Approval decision' : '审批决定',
};

String _shortTarget(String value) => value.length > 12
    ? '${value.substring(0, 8)}…${value.substring(value.length - 4)}'
    : value;

String _bindingLabel(OutboxEntry entry, bool english) {
  if (entry.kind == OutboxKind.project) {
    return english ? 'New project · no existing target' : '新项目 · 无现有目标';
  }
  final target = _shortTarget(entry.target);
  if (entry.kind == OutboxKind.decision) {
    final choice = entry.choice == 'approve'
        ? (english ? 'Approve' : '批准')
        : (english ? 'Reject' : '拒绝');
    return english
        ? 'Action $target · revision ${entry.revision} · original choice: $choice'
        : '动作 $target · 修订 ${entry.revision} · 原选择：$choice';
  }
  if (entry.kind == OutboxKind.session) {
    return english ? 'Target project $target' : '目标项目 $target';
  }
  return english ? 'Target conversation $target' : '目标会话 $target';
}

final class _RetryConfirmation {
  const _RetryConfirmation(this.payload);
  final String? payload;
}

class _RetryDialog extends StatefulWidget {
  const _RetryDialog({required this.entry, required this.english});
  final OutboxEntry entry;
  final bool english;

  @override
  State<_RetryDialog> createState() => _RetryDialogState();
}

class _RetryDialogState extends State<_RetryDialog> {
  final TextEditingController _controller = TextEditingController();
  String tr(String zh, String en) => widget.english ? en : zh;
  String get _payload => _controller.text.trim();
  bool get _validText =>
      _payload.isNotEmpty && widget.entry.matchesPayload(_payload);
  bool get _valid => widget.entry.kind.requiresText
      ? _validText
      : widget.entry.kind == OutboxKind.demoApproval
      ? widget.entry.matchesPayload('demo_marker')
      : widget.entry.kind == OutboxKind.decision;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final input = entry.kind.requiresText;
    return AlertDialog(
      title: Text(tr('核对原请求', 'Verify original request')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _kindLabel(entry.kind, widget.english),
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: 5),
            Text(_bindingLabel(entry, widget.english)),
            const SizedBox(height: 14),
            Text(
              input
                  ? tr(
                      '请输入原来的完整内容。只有校验摘要匹配才能重试同一个请求；不会生成新请求编号。',
                      'Re-enter the complete original text. Its digest must match before the same request can be retried. No new request ID will be generated.',
                    )
                  : tr(
                      '确认重试上方对应的原本机记录操作，仍然使用原请求编号。',
                      'Confirm retry of the exact local record operation above, reusing the same request ID.',
                    ),
            ),
            if (input) ...[
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('outbox-original-input'),
                controller: _controller,
                autocorrect: false,
                enableSuggestions: false,
                autofocus: true,
                minLines: 1,
                maxLines: entry.kind == OutboxKind.message ? 5 : 1,
                maxLength: entry.kind == OutboxKind.message
                    ? 2000
                    : entry.kind == OutboxKind.session
                    ? 100
                    : 80,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: tr('原始内容', 'Original text'),
                  border: const OutlineInputBorder(),
                  errorText: _payload.isNotEmpty && !_validText
                      ? tr('与原请求摘要不一致', 'Does not match the original digest')
                      : null,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('取消', 'Cancel')),
        ),
        FilledButton(
          key: const ValueKey('outbox-confirm-retry'),
          onPressed: _valid
              ? () => Navigator.pop(
                  context,
                  _RetryConfirmation(input ? _payload : null),
                )
              : null,
          child: Text(tr('确认重试原请求', 'Confirm retry')),
        ),
      ],
    );
  }
}
