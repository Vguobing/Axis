import 'package:material_ui/material_ui.dart';

import 'provider_usage_presentation.dart';

String _tr(bool en, String zh, String english) => en ? english : zh;
IconData _icon(ProviderUsageEntry entry) => switch (entry.measure.kind) {
  UsageMeasureKind.catalogue ||
  UsageMeasureKind.localRuntime => Icons.memory_outlined,
  UsageMeasureKind.prepaidBalance => Icons.account_balance_wallet_outlined,
  UsageMeasureKind.rateWindow => Icons.schedule_outlined,
};

/// Compact desktop status surface only. Inspection is not selection, login,
/// authorization or refresh. The caller owns trusted scope and detail actions.
class ProviderUsageBar extends StatelessWidget {
  const ProviderUsageBar({
    super.key,
    required this.entries,
    required this.english,
    required this.onInspect,
    required this.isCurrent,
    this.currentRouteKey,
    this.changes,
    this.resolveCurrent,
    this.clock,
    this.drawDivider = true,
  });
  final bool drawDivider;
  final List<ProviderUsageEntry> entries;
  final bool english;
  final ValueChanged<UsageEntryKey> onInspect;
  final bool Function() isCurrent;
  final UsageEntryKey? currentRouteKey;
  final Listenable? changes;
  final ProviderUsageEntry? Function(UsageEntryKey)? resolveCurrent;
  final DateTime Function()? clock;

  ProviderUsageEntry? _currentEntry(UsageEntryKey key) {
    if (!isCurrent()) return null;
    if (resolveCurrent != null) {
      final entry = resolveCurrent!(key);
      return entry?.key == key ? entry : null;
    }
    for (final entry in entries) {
      if (entry.key == key) return entry;
    }
    return null;
  }

  String _title(ProviderUsageEntry e) => e.title(english);
  TextSpan _span(
    ProviderUsageEntry e,
    DateTime now,
    TextStyle style,
    Color fg,
  ) => TextSpan(
    style: style.copyWith(color: fg),
    children: [
      TextSpan(
        text: _title(e),
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      TextSpan(text: '  ${e.summary(english, now)}'),
    ],
  );
  TextSpan _compactCatalogueSpan(
    ProviderUsageEntry e,
    DateTime now,
    TextStyle style,
    Color fg,
  ) => TextSpan(
    style: style.copyWith(color: fg),
    children: [
      TextSpan(
        text: _title(e),
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      TextSpan(text: '  ${e.status(english, now)}'),
    ],
  );

  double _measure(BuildContext context, InlineSpan span) {
    final painter = TextPainter(
      text: span,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    if (!isCurrent() ||
        entries.isEmpty ||
        entries.length > 128 ||
        entries.map((e) => e.key).toSet().length != entries.length) {
      return const SizedBox.shrink();
    }
    final colors = Theme.of(context).colorScheme;
    final style =
        Theme.of(context).textTheme.labelSmall ?? const TextStyle(fontSize: 11);
    final now = clock?.call() ?? DateTime.now();
    final synthetic = entries.any((e) => e.synthetic);
    final tag = _tr(english, '合成示例', 'UI sample');
    final height =
        (MediaQuery.textScalerOf(context).scale(style.fontSize ?? 11) + 14)
            .clamp(31.0, 52.0)
            .toDouble();
    return Material(
      color: colors.surfaceContainerLow,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (drawDivider) const Divider(height: 1),
          SizedBox(
            height: height,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: LayoutBuilder(
                builder: (ctx, limits) {
                  final tagWidth = synthetic
                      ? _measure(ctx, TextSpan(text: tag, style: style)) + 12
                      : 0.0;
                  final available = (limits.maxWidth - tagWidth)
                      .clamp(0.0, double.infinity)
                      .toDouble();
                  double width(ProviderUsageEntry e, bool chart) =>
                      _measure(ctx, _span(e, now, style, colors.onSurface)) +
                      14 +
                      5 +
                      14 +
                      2 +
                      (chart && e.percentAt(now) != null ? 25 : 0);
                  double group(bool chart) =>
                      entries.fold<double>(
                        0,
                        (sum, e) => sum + width(e, chart),
                      ) +
                      (entries.length * 4);
                  final chart = group(true) <= available;
                  // The ordinary desktop currently has exactly one verified
                  // local catalogue. Do not replace its identity with a "+1"
                  // roster when a narrow sidebar cannot fit the full sentence.
                  // Keep the same inspection action and full truthful tooltip.
                  if (entries.length == 1 &&
                      !synthetic &&
                      entries.single.measure is CatalogueUsage &&
                      group(false) > available) {
                    if (available < 24) return const SizedBox.shrink();
                    final e = entries.single;
                    final compactWidth =
                        _measure(
                          ctx,
                          _compactCatalogueSpan(
                            e,
                            now,
                            style,
                            colors.onSurface,
                          ),
                        ) +
                        14 +
                        5 +
                        14 +
                        2;
                    final iconOnly = compactWidth > available;
                    return Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: SizedBox(
                        width: iconOnly
                            ? available.clamp(0.0, 34.0).toDouble()
                            : compactWidth,
                        height: height - 3,
                        child: _chip(
                          ctx,
                          e,
                          now,
                          false,
                          style,
                          colors,
                          compactCatalogue: true,
                          iconOnly: iconOnly,
                        ),
                      ),
                    );
                  }
                  final shown = <UsageEntryKey>{};
                  if (group(chart) <= available) {
                    shown.addAll(entries.map((e) => e.key));
                  } else {
                    // Reserve space for an honest +N. Select priority entries while
                    // preserving their original order; no clipped money/window labels.
                    final reserve =
                        _measure(
                          ctx,
                          TextSpan(text: '+${entries.length}', style: style),
                        ) +
                        19;
                    final prioritized = [...entries]
                      ..sort((a, b) {
                        int priority(ProviderUsageEntry e) =>
                            e.key == currentRouteKey
                            ? 0
                            : e.warningAt(now)
                            ? 1
                            : 2;
                        final diff = priority(a).compareTo(priority(b));
                        return diff != 0
                            ? diff
                            : entries.indexOf(a).compareTo(entries.indexOf(b));
                      });
                    var used = 0.0;
                    for (final e in prioritized) {
                      final w = width(e, false) + 4;
                      if (used + w + reserve <= available) {
                        shown.add(e.key);
                        used += w;
                      }
                    }
                  }
                  final hidden = entries.length - shown.length;
                  return Row(
                    children: [
                      if (synthetic)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: Text(
                            tag,
                            style: style.copyWith(
                              color: colors.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      for (final e in entries.where(
                        (e) => shown.contains(e.key),
                      )) ...[
                        SizedBox(
                          width: width(e, chart),
                          height: height - 3,
                          child: _chip(ctx, e, now, chart, style, colors),
                        ),
                        const SizedBox(width: 4),
                      ],
                      if (hidden > 0)
                        Flexible(
                          child: Tooltip(
                            message: _tr(
                              english,
                              '查看全部 ${entries.length} 项模型与用量',
                              'View all ${entries.length} model & usage entries',
                            ),
                            child: TextButton(
                              key: const ValueKey('axis-usage-overflow'),
                              style: TextButton.styleFrom(
                                minimumSize: const Size(0, 24),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                ),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                foregroundColor: colors.onSurfaceVariant,
                              ),
                              onPressed: () => _overflow(ctx),
                              child: Text(
                                '+$hidden',
                                style: style,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _chip(
    BuildContext context,
    ProviderUsageEntry entry,
    DateTime now,
    bool chart,
    TextStyle style,
    ColorScheme colors, {
    bool compactCatalogue = false,
    bool iconOnly = false,
  }) {
    final percent = entry.percentAt(now),
        selected = entry.key == currentRouteKey;
    final low = percent != null && percent <= 20,
        unavailable =
            entry.stateAt(now) == UsageReadingState.fresh &&
            entry.measure is PrepaidBalanceUsage &&
            (entry.measure as PrepaidBalanceUsage).apiAvailable == false;
    final warning =
        low || unavailable || (compactCatalogue && entry.warningAt(now));
    final background = warning
        ? colors.tertiaryContainer
        : selected
        ? colors.primaryContainer
        : Colors.transparent;
    final fg = warning
        ? colors.onTertiaryContainer
        : selected
        ? colors.onPrimaryContainer
        : colors.onSurface;
    final detailHint = !entry.synthetic && entry.measure is CatalogueUsage
        ? _tr(
            english,
            'Ollama 目录 · 对话未接入 · 查看详情',
            'Ollama catalogue · Chat not connected · Inspect details',
          )
        : _tr(english, '查看详情', 'Inspect details');
    final description =
        '${entry.title(english)} · ${entry.summary(english, now)} · $detailHint';
    final Widget content = iconOnly
        ? FittedBox(
            fit: BoxFit.scaleDown,
            child: Icon(_icon(entry), size: 14, color: fg),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(_icon(entry), size: 14, color: fg),
              const SizedBox(width: 5),
              Text.rich(
                compactCatalogue
                    ? _compactCatalogueSpan(entry, now, style, fg)
                    : _span(entry, now, style, fg),
                maxLines: 1,
                softWrap: false,
              ),
              if (chart && percent != null) ...[
                const SizedBox(width: 5),
                SizedBox(
                  width: 20,
                  child: LinearProgressIndicator(
                    value: percent / 100,
                    minHeight: 3,
                    backgroundColor: fg.withValues(alpha: .18),
                    color: fg,
                  ),
                ),
              ],
            ],
          );
    return Semantics(
      selected: selected,
      child: Tooltip(
        excludeFromSemantics: compactCatalogue,
        message: description,
        child: TextButton(
          key: ValueKey(
            'axis-${entry.widgetId.startsWith('local-model-usage') ? entry.widgetId : 'usage-${entry.widgetId}'}',
          ),
          style: TextButton.styleFrom(
            backgroundColor: background,
            foregroundColor: fg,
            minimumSize: const Size(0, 24),
            padding: iconOnly
                ? EdgeInsets.zero
                : const EdgeInsets.symmetric(horizontal: 7),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(5),
            ),
          ),
          onPressed: () {
            if (_currentEntry(entry.key) != null) onInspect(entry.key);
          },
          child: compactCatalogue
              ? Semantics(
                  label: description,
                  excludeSemantics: true,
                  child: content,
                )
              : content,
        ),
      ),
    );
  }

  Future<void> _overflow(BuildContext context) async {
    if (!isCurrent()) return;
    if (entries.length == 1) {
      if (_currentEntry(entries.single.key) != null) {
        onInspect(entries.single.key);
      }
      return;
    }
    final selected = await showDialog<UsageEntryKey>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: .22),
      builder: (ctx) {
        Widget content() {
          if (!isCurrent()) {
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                _tr(english, '连接已变更，请重新打开。', 'Connection changed; reopen.'),
              ),
            );
          }
          final rows = <ProviderUsageEntry>[];
          for (final old in entries) {
            final latest = _currentEntry(old.key);
            if (latest != null) rows.add(latest);
          }
          if (rows.isEmpty) {
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                _tr(english, '账户列表已变更，请重新打开。', 'Account list changed; reopen.'),
              ),
            );
          }
          return ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 510, maxHeight: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 10, 10, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _tr(
                            english,
                            '模型与用量（${rows.length}）',
                            'Models & usage (${rows.length})',
                          ),
                          style: Theme.of(ctx).textTheme.titleMedium,
                        ),
                      ),
                      IconButton(
                        tooltip: _tr(english, '关闭', 'Close'),
                        onPressed: () => Navigator.pop(ctx),
                        icon: const Icon(Icons.close, size: 18),
                      ),
                    ],
                  ),
                ),
                if (rows.any((e) => e.synthetic))
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 5,
                    ),
                    child: Text(
                      _tr(
                        english,
                        '合成 UI 示例 · 未接入真实账户',
                        'Synthetic UI sample · no live accounts',
                      ),
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 10),
                    children: [
                      for (final e in rows)
                        ListTile(
                          key: ValueKey('axis-usage-roster-${e.widgetId}'),
                          leading: Icon(_icon(e), size: 17),
                          title: Text(e.title(english)),
                          subtitle: Text(
                            e.summary(english, clock?.call() ?? DateTime.now()),
                          ),
                          selected: e.key == currentRouteKey,
                          trailing: const Icon(Icons.chevron_right, size: 17),
                          onTap: () {
                            if (_currentEntry(e.key) != null) {
                              Navigator.pop(ctx, e.key);
                            }
                          },
                        ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }

        return Dialog(
          alignment: Alignment.bottomLeft,
          insetPadding: const EdgeInsets.fromLTRB(12, 12, 12, 43),
          child: changes == null
              ? content()
              : ListenableBuilder(
                  listenable: changes!,
                  builder: (_, _) => content(),
                ),
        );
      },
    );
    if (selected != null &&
        context.mounted &&
        _currentEntry(selected) != null) {
      onInspect(selected);
    }
  }
}

/// Read-only current conversation binding. It has no picker, chevron, tap or
/// provider callback and cannot be changed by inspecting another account.
class ConversationRouteBadge extends StatelessWidget {
  const ConversationRouteBadge({
    super.key,
    required this.route,
    required this.english,
  });
  final ConversationRoutePresentation route;
  final bool english;
  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall,
        colors = Theme.of(context).colorScheme;
    final label = route.label(english);
    final meaning =
        '${_tr(english, '当前会话执行路线', 'Current conversation route')}：$label';
    final boundary = route.synthetic
        ? ''
        : _tr(
            english,
            '。固定回执，未接入真实模型、命令或工程文件。',
            '. Scripted replies; no live model, command or project file connection.',
          );
    return Tooltip(
      message: '$meaning$boundary',
      child: Semantics(
        label: '$meaning$boundary',
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.route_outlined,
              size: 13,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                label,
                key: const ValueKey('axis-conversation-route-label'),
                style: style?.copyWith(
                  color: colors.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _time(DateTime time) {
  final d = time.toLocal();
  String p(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${p(d.month)}-${p(d.day)} ${p(d.hour)}:${p(d.minute)}:${p(d.second)}';
}

/// Generic detail for the synthetic account/usage presentation. A future
/// trusted integration may provide an explicit scoped one-shot callback; no
/// method here fetches or discovers an account automatically.
Future<void> showProviderUsageDetails(
  BuildContext context, {
  required UsageEntryKey key,
  required ProviderUsageEntry? Function(UsageEntryKey) resolve,
  required bool Function() isCurrent,
  required bool english,
  required Listenable changes,
  DateTime Function()? clock,
  Future<void> Function(UsageEntryKey)? onRefreshConfirmed,
}) async {
  if (!isCurrent() || resolve(key)?.key != key) return;
  bool busy = false, readFailed = false;
  await showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: .22),
    builder: (dialog) => StatefulBuilder(
      builder: (inner, setDialog) => ListenableBuilder(
        listenable: changes,
        builder: (ctx, _) {
          final e = isCurrent() ? resolve(key) : null,
              now = clock?.call() ?? DateTime.now();
          if (e == null || e.key != key) {
            return Dialog(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Text(
                  _tr(
                    english,
                    '账户范围已变更，请重新打开。',
                    'Account scope changed; reopen.',
                  ),
                ),
              ),
            );
          }
          final m = e.measure,
              s = e.stateAt(now),
              style = Theme.of(ctx).textTheme.bodySmall,
              colors = Theme.of(ctx).colorScheme;
          final actual = s == UsageReadingState.fresh;
          String valueLabel(String zh, String en) => _tr(english, zh, en);
          Widget line(String label, String value) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 2,
                  child: Text(
                    label,
                    style: style?.copyWith(color: colors.onSurfaceVariant),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(flex: 3, child: Text(value, style: style)),
              ],
            ),
          );
          Future<void> confirm() async {
            if (busy ||
                onRefreshConfirmed == null ||
                !isCurrent() ||
                resolve(key)?.key != key) {
              return;
            }
            final ok = await showDialog<bool>(
              context: ctx,
              builder: (c) => AlertDialog(
                title: Text(_tr(english, '明确读取此项？', 'Read this entry?')),
                content: Text(
                  _tr(
                    english,
                    '仅查询 ${e.title(english)} 的状态，不切换当前会话、不会运行模型。',
                    'Read ${e.title(english)} only. This does not switch the current conversation or run a model.',
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c, false),
                    child: Text(_tr(english, '取消', 'Cancel')),
                  ),
                  FilledButton(
                    key: const ValueKey('axis-confirm-usage-read'),
                    onPressed: () => Navigator.pop(c, true),
                    child: Text(_tr(english, '确认读取', 'Confirm read')),
                  ),
                ],
              ),
            );
            if (ok != true ||
                !ctx.mounted ||
                !isCurrent() ||
                resolve(key)?.key != key ||
                busy) {
              return;
            }
            setDialog(() {
              busy = true;
              readFailed = false;
            });
            try {
              await onRefreshConfirmed(key);
            } catch (_) {
              if (ctx.mounted) setDialog(() => readFailed = true);
            } finally {
              if (ctx.mounted) setDialog(() => busy = false);
            }
          }

          return Dialog(
            alignment: Alignment.bottomLeft,
            insetPadding: const EdgeInsets.fromLTRB(12, 12, 12, 43),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 470, maxHeight: 540),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            e.title(english),
                            style: Theme.of(ctx).textTheme.titleMedium,
                          ),
                        ),
                        IconButton(
                          tooltip: _tr(english, '关闭', 'Close'),
                          onPressed: () => Navigator.pop(dialog),
                          icon: const Icon(Icons.close, size: 18),
                        ),
                      ],
                    ),
                    if (e.synthetic)
                      Text(
                        _tr(
                          english,
                          '合成 UI 示例 · 未连接真实账户/业务',
                          'Synthetic UI sample · no live account or product route',
                        ),
                        style: style?.copyWith(color: colors.onSurfaceVariant),
                      ),
                    const SizedBox(height: 10),
                    Text(
                      e.summary(english, now),
                      style: Theme.of(ctx).textTheme.titleSmall,
                    ),
                    const SizedBox(height: 8),
                    const Divider(height: 1),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            line(valueLabel('来源', 'Source'), switch (m.kind) {
                              UsageMeasureKind.catalogue => valueLabel(
                                '本机目录观察',
                                'Local catalogue observation',
                              ),
                              UsageMeasureKind.localRuntime => valueLabel(
                                '本机技术测试示例',
                                'Local technical fixture',
                              ),
                              UsageMeasureKind.prepaidBalance => valueLabel(
                                '官方预付余额接口（示例）',
                                'Official prepaid balance interface (sample)',
                              ),
                              UsageMeasureKind.rateWindow => valueLabel(
                                '独立用量窗口（示例）',
                                'Independent usage window (sample)',
                              ),
                            }),
                            line(
                              valueLabel('状态', 'State'),
                              e.status(english, now),
                            ),
                            line(
                              valueLabel('最近观察', 'Last observed'),
                              e.observedAt == null
                                  ? valueLabel('未知', 'Unknown')
                                  : _time(e.observedAt!),
                            ),
                            line(
                              valueLabel('最近尝试', 'Last attempt'),
                              e.lastAttemptAt == null
                                  ? valueLabel('未读取', 'Not read')
                                  : _time(e.lastAttemptAt!),
                            ),
                            if (!actual && m.hasValue)
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: 7,
                                  bottom: 6,
                                ),
                                child: Text(
                                  valueLabel(
                                    '以下为上次记录，不代表当前可用。',
                                    'Previous observation only; not current availability.',
                                  ),
                                  style: style?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            if (m is LocalRuntimeUsage) ...[
                              line(
                                valueLabel('运行观察', 'Run observation'),
                                m.running == null
                                    ? valueLabel('未知', 'Unknown')
                                    : m.running == true
                                    ? valueLabel('本机运行', 'Running locally')
                                    : valueLabel('未运行', 'Not running'),
                              ),
                              line(
                                valueLabel('剩余额度', 'Remaining quota'),
                                valueLabel(
                                  '不适用／未知',
                                  'Not applicable / unknown',
                                ),
                              ),
                            ],
                            if (m is CatalogueUsage) ...[
                              line(
                                valueLabel('目录候选', 'Catalogue candidates'),
                                m.candidates?.toString() ??
                                    valueLabel('未知', 'Unknown'),
                              ),
                              line(
                                valueLabel('运行状态', 'Execution'),
                                valueLabel('未测试', 'Not tested'),
                              ),
                              line(
                                valueLabel('剩余额度', 'Remaining quota'),
                                valueLabel('未知', 'Unknown'),
                              ),
                            ],
                            if (m is PrepaidBalanceUsage) ...[
                              line(
                                valueLabel('账户身份', 'Account identity'),
                                valueLabel('未返回', 'Not returned'),
                              ),
                              if (m.balances == null || m.balances!.isEmpty)
                                line(
                                  valueLabel('余额', 'Balance'),
                                  valueLabel('无可验证数据', 'No observed value'),
                                )
                              else
                                for (final b in m.balances!) ...[
                                  line(
                                    '${valueLabel('余额', 'Balance')} (${b.code})',
                                    b.formatted,
                                  ),
                                  if (b.granted != null)
                                    line(
                                      valueLabel('赠送余额', 'Granted'),
                                      b.granted!,
                                    ),
                                  if (b.toppedUp != null)
                                    line(
                                      valueLabel('充值余额', 'Topped up'),
                                      b.toppedUp!,
                                    ),
                                ],
                              line(
                                valueLabel('接口状态', 'API status'),
                                m.apiAvailable == null
                                    ? valueLabel('未知', 'Unknown')
                                    : m.apiAvailable == true
                                    ? valueLabel('来源报告可用', 'Reported available')
                                    : valueLabel(
                                        '来源报告不可用',
                                        'Reported unavailable',
                                      ),
                              ),
                              line(
                                valueLabel('Token 用量', 'Token usage'),
                                valueLabel('未知', 'Unknown'),
                              ),
                            ],
                            if (m is RateWindowUsage) ...[
                              line(
                                valueLabel('窗口', 'Window'),
                                m.period(english),
                              ),
                              line(
                                valueLabel('剩余比例', 'Remaining'),
                                m.remainingPercent == null
                                    ? valueLabel('未知', 'Unknown')
                                    : '${m.remainingPercent}%',
                              ),
                              line(
                                valueLabel('重置时间（本地）', 'Reset time (local)'),
                                m.resetAt == null
                                    ? valueLabel('未知', 'Unknown')
                                    : _time(m.resetAt!),
                              ),
                            ],
                            const SizedBox(height: 9),
                            Text(
                              valueLabel(
                                '仅手动读取，不自动查询或切换会话。',
                                'Manual reads only. No polling or automatic route switching.',
                              ),
                              style: style?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (readFailed)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(
                          _tr(
                            english,
                            '无法确认读取结果，请检查状态后再手动读取。',
                            'Read could not be confirmed. Check status before another manual read.',
                          ),
                          style: style?.copyWith(color: colors.error),
                        ),
                      ),
                    if (onRefreshConfirmed != null) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: FilledButton.tonal(
                          key: const ValueKey('axis-usage-manual-read'),
                          onPressed: busy ? null : confirm,
                          child: Text(
                            busy
                                ? valueLabel('读取中', 'Reading')
                                : valueLabel('手动读取', 'Read manually'),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}
