// Intentionally a separate target, not imported by the ordinary product.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'axis_theme.dart';
import 'local_project_preview_flow.dart';
import 'local_project_preview_qa.dart';

void main() => runApp(
  MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AxisTheme.create(Brightness.light),
    darkTheme: AxisTheme.create(Brightness.dark),
    home: const _QA(),
  ),
);

// A failed open is deliberately ambiguous: the native revocation response may
// have been lost. Only definite outcomes returned after acknowledged cleanup
// allow another independently verified visit in this disposable QA app.
({String message, bool requiresExit}) localPreviewQACompletion(
  LocalProjectPreviewOutcome outcome,
) => switch (outcome) {
  LocalProjectPreviewOutcome.closed => (
    message: '预览已关闭，本次文件权限撤销已确认。',
    requiresExit: false,
  ),
  LocalProjectPreviewOutcome.cancelled => (
    message: '本次选择已取消，文件权限撤销已确认。',
    requiresExit: false,
  ),
  LocalProjectPreviewOutcome.changed => (
    message: '本次预览已停止，文件权限撤销已确认。',
    requiresExit: false,
  ),
  LocalProjectPreviewOutcome.failed => (
    message: '无法确认本次文件权限已撤销。请关闭此独立验证程序；不会开启下一次预览。',
    requiresExit: true,
  ),
};

class _QA extends StatefulWidget {
  const _QA();
  @override
  State<_QA> createState() => _QAState();
}

class _QAState extends State<_QA> {
  final _token = TextEditingController();
  final _native = const NativeLocalProjectPreview();
  LocalPreviewQAScope? _scope;
  LocalPreviewQAVerifier? _verified;
  bool _busy = false;
  bool _mustQuit = false;
  String _status = '正在检查独立签名配置…';
  int _epoch = 0;
  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final raw = await NativeLocalProjectPreview.channel
          .invokeMethod<Object?>('qaScope')
          .timeout(const Duration(seconds: 3));
      final scope = LocalPreviewQAScope.parse(raw);
      if (mounted) {
        setState(() {
          _scope = scope;
          _status = scope == null ? '没有有效的独立签名清单，所有操作已关闭。' : '请核实本次独立合成测试主机。';
        });
      }
    } catch (_) {
      if (mounted) setState(() => _status = '独立签名配置不可用，所有操作已关闭。');
    }
  }

  Future<void> _verify() async {
    final scope = _scope;
    if (scope == null || _busy || _mustQuit) return;
    final verifier = LocalPreviewQAVerifier(scope, _token.text.trim());
    _token.clear();
    final epoch = ++_epoch;
    setState(() {
      _busy = true;
      _verified = null;
      _status = '正在确认合成主机身份…';
    });
    final ok = await verifier.verify();
    if (mounted && epoch == _epoch) {
      setState(() {
        _busy = false;
        _verified = ok ? verifier : null;
        _status = ok
            ? '已核实独立合成主机。点击下方按钮，仅选择测试 project 文件夹。'
            : '主机身份不匹配，没有取得文件权限。';
      });
    }
  }

  Future<void> _preview() async {
    final verifier = _verified, scope = _scope;
    if (verifier == null || scope == null || _busy || _mustQuit) return;
    final epoch = ++_epoch;
    setState(() {
      _busy = true;
      _status = '等待您本人选择测试文件夹…';
    });
    bool current() =>
        mounted && epoch == _epoch && identical(_verified, verifier);
    final result = await _native.open(
      english: false,
      isCurrent: current,
      verifyCurrent: verifier.verify,
      qaScope: scope.dto,
    );
    if (current()) {
      setState(() {
        _busy = false;
        _verified = null;
        final completion = localPreviewQACompletion(result);
        _mustQuit = completion.requiresExit;
        _status = completion.message;
      });
    }
  }

  @override
  void dispose() {
    _epoch++;
    _verified = null;
    _token.dispose();
    unawaited(_native.cancelAll());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '独立文件预览验证',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 12),
                const Text('仅合成数据。此程序不连接正式项目、模型或手机，不记住目录权限。'),
                const SizedBox(height: 24),
                Text(_status),
                if (_scope != null &&
                    _verified == null &&
                    !_busy &&
                    !_mustQuit) ...[
                  const SizedBox(height: 16),
                  TextField(
                    controller: _token,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: '本次合成测试令牌（不是您的真实令牌）',
                    ),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: _verify, child: const Text('核实测试主机')),
                ],
                if (_verified != null && !_busy && !_mustQuit) ...[
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _preview,
                    child: const Text('选择测试文件夹 · 仅本次'),
                  ),
                ],
                if (_busy) ...[
                  const SizedBox(height: 20),
                  const LinearProgressIndicator(),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
