import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'axis_api.dart';
import 'local_model_inventory.dart';

typedef _Binding = ({AxisApi api, LocalInventoryScope scope});

// Scoped, in-memory read model. Binding reads cached status once only; there
// is no periodic daemon refresh, no persisted data and no automatic retry.
class LocalModelStatusController extends ChangeNotifier {
  _Binding? _binding;
  bool Function()? _current;
  int _epoch = 0;
  bool _disposed = false;
  bool loading = false, failed = false;
  LocalModelInventory? inventory;
  Timer? _clock;
  Object? get identity => _binding;
  bool get bound => _binding != null;
  void bind(AxisApi api, LocalInventoryScope scope, bool Function() current) {
    final next = (api: api, scope: scope);
    if (_binding == next) return;
    clear();
    _binding = next;
    _current = current;
    // Local presentation clock only, never polls a host or daemon.
    var lastStale = false;
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!isCurrent(next)) {
        clear();
        return;
      }
      final stale = inventory?.expiredAt(DateTime.now()) ?? false;
      if (stale != lastStale) {
        lastStale = stale;
        notifyListeners();
      }
    });
    unawaited(_read(refresh: false, expected: next));
  }

  void clear() {
    _epoch++;
    _binding?.api.cancelLocalModelInventory();
    _binding = null;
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
      expected == _binding &&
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
  });
  final LocalModelStatusController controller;
  final bool english;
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
      if (!controller.isCurrent(controller.identity)) {
        return const SizedBox.shrink();
      }
      final scheme = Theme.of(ctx).colorScheme,
          style = Theme.of(ctx).textTheme.labelSmall;
      return Material(
        color: scheme.surfaceContainerLow,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Divider(height: 1),
            SizedBox(
              height: 31,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    Flexible(
                      child: TextButton(
                        key: const ValueKey('axis-local-model-usage'),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 28),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          foregroundColor: scheme.onSurface,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                        onPressed: () => _details(ctx),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.memory_outlined,
                              size: 14,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              tr('本机', 'Local'),
                              style: style?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 7),
                            Flexible(
                              child: Text(
                                label(),
                                style: style?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                              ),
                            ),
                            const SizedBox(width: 3),
                            Icon(
                              Icons.expand_less,
                              size: 13,
                              color: scheme.onSurfaceVariant,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        tr('剩余 — 未知', 'Remaining — unknown'),
                        style: style?.copyWith(color: scheme.onSurfaceVariant),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
  void _details(BuildContext context) {
    final scope = controller.identity;
    if (!controller.isCurrent(scope)) return;
    showDialog<void>(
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
                        tr(
                          '目录观察 · Ollama 本机接口',
                          'Catalogue · local Ollama endpoint',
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
                                          '${_size(model.sizeBytes)}  ·  ${tr('GGUF 目录候选 · 未测试', 'GGUF catalogue candidate · Not tested')}',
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
                                    '目录不证明已安装权重、模型可运行或账户已登录。没有外部账户、余额或推理用量证据。',
                                    'Catalogue does not prove installed weights, runnable models or signed-in accounts. No external account, balance or inference usage evidence.',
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
