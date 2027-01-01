import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'axis_api.dart';
import 'local_model_inventory.dart';
import 'provider_usage_presentation.dart';
import 'provider_usage_bar.dart';

typedef _Binding = ({AxisApi api, LocalInventoryScope scope});

// Scoped, in-memory read model. Binding reads cached status once only; there
// is no periodic daemon refresh, no persisted data and no automatic retry.
class LocalModelStatusController extends ChangeNotifier {
  _Binding? _binding;
  Object? _identity;
  bool Function()? _current;
  int _epoch = 0;
  bool _disposed = false;
  bool loading = false, failed = false;
  LocalModelInventory? inventory;
  Timer? _clock;
  Object? get identity => _identity;
  bool get bound => _binding != null;
  void bind(AxisApi api, LocalInventoryScope scope, bool Function() current) {
    final next = (api: api, scope: scope);
    if (_binding == next) return;
    clear();
    _binding = next;
    final identity = _identity = Object();
    _current = current;
    // Local presentation clock only, never polls a host or daemon.
    var lastStale = false;
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!isCurrent(identity)) {
        clear();
        return;
      }
      final stale = inventory?.expiredAt(DateTime.now()) ?? false;
      if (stale != lastStale) {
        lastStale = stale;
        notifyListeners();
      }
    });
    unawaited(_read(refresh: false, expected: identity));
  }

  void clear() {
    _epoch++;
    _binding?.api.cancelLocalModelInventory();
    _binding = null;
    _identity = null;
    _current = null;
    _clock?.cancel();
    _clock = null;
    inventory = null;
    loading = false;
    failed = false;
    if (!_disposed) notifyListeners();
  }

  bool isCurrent(Object? expected) =>
      !_disposed &&
      expected != null &&
      identical(expected, _identity) &&
      (_current?.call() ?? false);
  Future<void> readCached(Object? expected) =>
      _read(refresh: false, expected: expected);
  Future<void> refreshConfirmed(Object? expected) =>
      _read(refresh: true, expected: expected);
  Future<void> _read({required bool refresh, required Object? expected}) async {
    if (loading || !isCurrent(expected)) return;
    final binding = _binding!, epoch = _epoch;
    loading = true;
    failed = false;
    notifyListeners();
    try {
      final value = refresh
          ? await binding.api.refreshLocalModelInventory(confirmed: true)
          : await binding.api.localModelInventoryStatus();
      if (epoch == _epoch && isCurrent(expected)) inventory = value;
    } catch (_) {
      if (epoch == _epoch && isCurrent(expected)) failed = true;
    } finally {
      if (!_disposed && epoch == _epoch) {
        if (!isCurrent(expected)) {
          clear();
        } else {
          loading = false;
          notifyListeners();
        }
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    clear();
    super.dispose();
  }
}

class LocalModelStatusBar extends StatelessWidget {
  const LocalModelStatusBar({
    super.key,
    required this.controller,
    required this.english,
    this.drawDivider = true,
    this.onModelPreferences,
  });
  final bool drawDivider;
  final LocalModelStatusController controller;
  final bool english;
  final VoidCallback? onModelPreferences;
  String tr(String zh, String en) => english ? en : zh;
  String label() {
    final i = controller.inventory;
    if (controller.loading || i?.refreshing == true) {
      return tr('读取中', 'Reading');
    }
    if (controller.failed) return tr('状态待核实', 'Unconfirmed');
    if (i == null || i.models == null) return tr('未读取', 'Not observed');
    final count = i.models!.length;
    return i.expiredAt(DateTime.now())
        ? tr('$count 项 · 过期', '$count · Stale')
        : tr('$count 项候选', '$count candidates');
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (ctx, _) {
      final scope = controller.identity;
      if (!controller.isCurrent(scope)) {
        // No current proof: do not construct a verified catalogue entry or retain
        // its old count. A local Settings destination remains honest and usable.
        return onModelPreferences == null
            ? const SizedBox.shrink()
            : _unknown(ctx);
      }
      final entry = ProviderUsageEntry.verifiedCatalogue(
        inventory: controller.inventory,
        loading: controller.loading,
        failed: controller.failed,
        now: DateTime.now(),
      );
      return ProviderUsageBar(
        entries: [entry],
        english: english,
        drawDivider: drawDivider,
        changes: controller,
        isCurrent: () => controller.isCurrent(scope),
        onInspect: (key) {
          if (key == entry.key && controller.isCurrent(scope)) {
            _details(ctx, scope);
          }
        },
      );
    },
  );
  Widget _unknown(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final status = tr('本机模型 · 状态未知', 'Local models · Unknown');
    final tip = tr(
      '本机模型状态未知 · 打开模型与服务设置',
      'Local model status unknown · Open Models & services settings',
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (drawDivider) const Divider(height: 1),
        LayoutBuilder(
          builder: (ctx, constraints) {
            final compact =
                constraints.maxWidth < MediaQuery.textScalerOf(ctx).scale(190);
            final style = Theme.of(ctx).textTheme.labelSmall;
            final height =
                (MediaQuery.textScalerOf(ctx).scale(style?.fontSize ?? 11) + 14)
                    .clamp(31.0, 52.0)
                    .toDouble();
            return Align(
              alignment: AlignmentDirectional.centerStart,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Tooltip(
                  message: tip,
                  child: TextButton(
                    key: const ValueKey('axis-local-model-unknown'),
                    onPressed: onModelPreferences,
                    style: TextButton.styleFrom(
                      minimumSize: Size(0, height),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: colors.onSurfaceVariant,
                      padding: const EdgeInsets.symmetric(horizontal: 7),
                    ),
                    child: compact
                        ? const Icon(Icons.memory_outlined, size: 15)
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.memory_outlined, size: 15),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  status,
                                  style: style,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
  }

  Future<void> _details(BuildContext context, Object? scope) async {
    if (!controller.isCurrent(scope)) return;
    final openSettings = await showDialog<bool>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.22),
      builder: (ctx) => ListenableBuilder(
        listenable: controller,
        builder: (inner, _) {
          final i = controller.inventory;
          final active = controller.isCurrent(scope);
          final scheme = Theme.of(inner).colorScheme;
          return Dialog(
            alignment: Alignment.bottomLeft,
            insetPadding: const EdgeInsets.fromLTRB(12, 12, 12, 43),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 470, maxHeight: 560),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 17, 20, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            tr('本机模型与用量', 'Local models & usage'),
                            style: Theme.of(inner).textTheme.titleMedium,
                          ),
                        ),
                        if (onModelPreferences != null)
                          IconButton(
                            key: const ValueKey('axis-local-model-settings'),
                            tooltip: tr(
                              '模型与服务设置',
                              'Models & services settings',
                            ),
                            onPressed: () => Navigator.pop(ctx, true),
                            icon: const Icon(Icons.settings_outlined, size: 18),
                          ),
                        IconButton(
                          tooltip: tr('关闭', 'Close'),
                          onPressed: () => Navigator.pop(ctx),
                          icon: const Icon(Icons.close, size: 18),
                        ),
                      ],
                    ),
                    if (!active)
                      Text(
                        tr(
                          '连接已变更。请关闭此窗口后重新打开详情。',
                          'Connection changed. Close and reopen details.',
                        ),
                      )
                    else ...[
                      Text(
                        tr('Ollama · 本机模型目录', 'Ollama · Local model catalogue'),
                        style: Theme.of(inner).textTheme.bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: 12),
                      // The current capability only reads a catalogue. A fresh
                      // candidate must never look like a selectable chat model.
                      Text(
                        tr('模型对话尚未接入', 'Model chat not connected'),
                        key: const ValueKey('axis-local-chat-unavailable'),
                        style: Theme.of(inner).textTheme.titleSmall,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        tr(
                          '可先读取本机目录。当前不能选择模型、生成回复或查询实际额度。',
                          'Read the local catalogue first. Model selection, replies and actual quota queries are not available.',
                        ),
                        style: Theme.of(inner).textTheme.bodySmall
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        children: [
                          Text(
                            label(),
                            style: Theme.of(inner).textTheme.titleSmall,
                          ),
                          Text(
                            tr('剩余额度：未知', 'Remaining quota: unknown'),
                            style: Theme.of(inner).textTheme.bodySmall,
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (i?.observedAt != null)
                        Text(
                          '${tr('上次观察', 'Last observed')} ${_time(i!.observedAt!)}${i.expiredAt(DateTime.now()) ? tr(' · 已过期', ' · Stale') : ''}',
                          style: Theme.of(inner).textTheme.bodySmall,
                        ),
                      if (i?.lastAttemptAt != null)
                        Text(
                          '${tr('上次尝试', 'Last attempt')} ${_time(i!.lastAttemptAt!)}',
                          style: Theme.of(inner).textTheme.bodySmall,
                        ),
                      if (controller.failed ||
                          (i?.reason != null &&
                              !{'expired', 'not_observed'}.contains(i?.reason)))
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            tr(
                              '无法确认最新目录。旧记录不代表当前状态。',
                              'Latest catalogue could not be confirmed. Previous observations are not current.',
                            ),
                            style: Theme.of(inner).textTheme.bodySmall
                                ?.copyWith(color: scheme.error),
                          ),
                        ),
                      if (i?.listed != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            tr(
                              '目录 ${i!.listed} 行 · ${i.models!.length} 项候选 · ${i.excluded} 行未确认',
                              '${i.listed} rows · ${i.models!.length} candidates · ${i.excluded} unverified',
                            ),
                            style: Theme.of(inner).textTheme.bodySmall,
                          ),
                        ),
                      const SizedBox(height: 12),
                      const Divider(height: 1),
                      Flexible(
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (i?.models == null)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 14,
                                  ),
                                  child: Text(
                                    tr(
                                      '尚无目录证据。',
                                      'No catalogue observation yet.',
                                    ),
                                  ),
                                )
                              else if (i!.models!.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 14,
                                  ),
                                  child: Text(
                                    tr(
                                      '没有符合条件的目录候选。',
                                      'No matching catalogue candidates.',
                                    ),
                                  ),
                                )
                              else
                                for (final model in i.models!) ...[
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 9,
                                    ),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          model.name,
                                          style: Theme.of(inner)
                                              .textTheme
                                              .bodyMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          '${_size(model.sizeBytes)}  ·  ${tr('GGUF 候选 · 未测试 · 暂不可选', 'GGUF candidate · Untested · Not selectable')}',
                                          style: Theme.of(inner)
                                              .textTheme
                                              .bodySmall
                                              ?.copyWith(
                                                color: scheme.onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const Divider(height: 1),
                                ],
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 10,
                                ),
                                child: Text(
                                  tr(
                                    '目录记录不代表模型可运行，也不代表账户已登录或额度可查。',
                                    'Catalogue entries do not prove runnable models, signed-in accounts or available quota.',
                                  ),
                                  style: Theme.of(inner).textTheme.bodySmall
                                      ?.copyWith(
                                        color: scheme.onSurfaceVariant,
                                      ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        alignment: WrapAlignment.end,
                        children: [
                          TextButton(
                            onPressed: controller.loading
                                ? null
                                : () => unawaited(controller.readCached(scope)),
                            child: Text(tr('查看缓存', 'Read cache')),
                          ),
                          FilledButton.tonal(
                            key: const ValueKey('axis-local-model-refresh'),
                            onPressed:
                                controller.loading || i?.refreshing == true
                                ? null
                                : () => _confirm(inner, scope),
                            child: Text(
                              tr('读取本机目录', 'Refresh local catalogue'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    if (openSettings == true && context.mounted) onModelPreferences?.call();
  }

  Future<void> _confirm(BuildContext context, Object? scope) async {
    if (!controller.isCurrent(scope)) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('读取本机模型目录？', 'Read the local model catalogue?')),
        content: Text(
          tr(
            '只向当前已验证主机请求一次本机 Ollama 模型目录。不运行模型、不读取外部账户、不下载模型或查询额度。',
            'Ask the verified host once for its local Ollama catalogue. No inference, external accounts, model downloads or quota queries.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(tr('取消', 'Cancel')),
          ),
          FilledButton(
            key: const ValueKey('axis-confirm-local-model-refresh'),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(tr('确认读取', 'Confirm read')),
          ),
        ],
      ),
    );
    if (ok == true && controller.isCurrent(scope)) {
      await controller.refreshConfirmed(scope);
    }
  }

  static String _time(int millis) {
    final d = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
    String p(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${p(d.month)}-${p(d.day)} ${p(d.hour)}:${p(d.minute)}:${p(d.second)}';
  }

  static String _size(int bytes) => bytes >= 1000000000
      ? '${(bytes / 1000000000).toStringAsFixed(2)} GB'
      : bytes >= 1000000
      ? '${(bytes / 1000000).toStringAsFixed(1)} MB'
      : '$bytes B';
}
