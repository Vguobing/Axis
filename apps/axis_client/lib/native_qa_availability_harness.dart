// Alternate dedicated QA-only entrypoint. Never invokes AxisApp/main,
// normal host/credential channels, AxisApi, inference, or native launch.
// No user token/path/config is returned to Dart; scope/port are nonsecret
// metadata exclusively from the independently signed availability profile.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'native_model_qa.dart';

void main() => runApp(const MaterialApp(home: NativeQAAvailabilityHarness()));

class NativeQAAvailabilityController {
  final MethodChannel channel;
  NativeQABinding? _binding;
  int _epoch = 0;
  bool _active = false, _authorized = false;
  NativeQAAvailabilityController({
    this.channel = const MethodChannel('axis/native-model-qa'),
  });
  bool get authorized => _authorized;
  Future<String> _state(String method, Map<String, dynamic>? args) async {
    try {
      final result = await channel.invokeMapMethod<String, dynamic>(
        method,
        args,
      );
      final state = result?['state'];
      if (result?.length != 1 ||
          state is! String ||
          ![
            'available',
            'unavailable',
            'cancelled',
            'invalid',
            'launchUnknown',
          ].contains(state)) {
        return 'unavailable';
      }
      return state;
    } catch (_) {
      return 'unavailable';
    }
  }

  // User-initiated only. First ask the signed native profile for its exact
  // nonsecret scope; never supply executable path, credential or host config.
  Future<String> authorize({required bool explicit}) async {
    if (!explicit || _active) return 'unavailable';
    _active = true;
    _authorized = false;
    final epoch = ++_epoch;
    try {
      final r = await channel.invokeMapMethod<String, dynamic>('profile');
      if (epoch != _epoch ||
          r?.length != 3 ||
          r?['state'] != 'profile' ||
          r?['scope'] is! Map ||
          r?['port'] is! int) {
        return 'unavailable';
      }
      final s = Map<String, dynamic>.from(r!['scope'] as Map);
      final b = NativeQABinding(
        host: (
          runtimeId: s['runtimeId'] as String,
          instanceId: s['instanceId'] as String,
          port: r['port'] as int,
          journalId: s['journalId'] as String,
        ),
        projectId: s['projectId'] as String,
        sessionId: s['sessionId'] as String,
        requestId: s['requestId'] as String,
        approvalId: s['approvalId'] as String,
        manifestDigest: s['manifestDigest'] as String,
      );
      if (s.length != b.scope.length ||
          b.scope.entries.any((e) => s[e.key] != e.value) ||
          s['modelBytes'] is! int) {
        return 'unavailable';
      }
      _binding = b;
      final state = await _state('authorizeFixture', {
        'scope': b.scope,
        'port': b.host.port,
      });
      if (epoch != _epoch) return 'unavailable';
      _authorized = state == 'available';
      return state;
    } catch (_) {
      return 'unavailable';
    } finally {
      if (epoch == _epoch) _active = false;
    }
  }

  Future<String> check({required bool explicit}) async {
    final b = _binding;
    if (!explicit || _active || !_authorized || b == null) return 'unavailable';
    _active = true;
    final epoch = _epoch;
    try {
      final result = await _state('availability', {
        'scope': b.scope,
        'port': b.host.port,
      });
      if (epoch != _epoch) return 'unavailable';
      _authorized = result == 'available';
      return result;
    } finally {
      if (epoch == _epoch) _active = false;
    }
  }

  Future<void> cancel() async {
    final hadAttempt = _active || _binding != null;
    _epoch++;
    _active = false;
    _authorized = false;
    _binding = null;
    if (hadAttempt) await _state('cancel', null);
  }
}

class NativeQAAvailabilityHarness extends StatefulWidget {
  const NativeQAAvailabilityHarness({super.key, this.controller});
  final NativeQAAvailabilityController? controller;
  @override
  State<NativeQAAvailabilityHarness> createState() =>
      _NativeQAAvailabilityHarnessState();
}

class _NativeQAAvailabilityHarnessState
    extends State<NativeQAAvailabilityHarness>
    with WidgetsBindingObserver {
  late final NativeQAAvailabilityController controller =
      widget.controller ?? NativeQAAvailabilityController();
  String state = '未授权';
  bool busy = false;
  int uiEpoch = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState value) {
    if (value != AppLifecycleState.resumed) {
      uiEpoch++;
      unawaited(controller.cancel());
      if (mounted) {
        setState(() {
          state = '授权已清除';
          busy = false;
        });
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(controller.cancel());
    super.dispose();
  }

  Future<void> action(Future<String> Function() run) async {
    final epoch = ++uiEpoch;
    setState(() => busy = true);
    final result = await run();
    if (mounted && epoch == uiEpoch) {
      setState(() {
        state = result == 'available'
            ? '已验证专用临时主机'
            : result == 'cancelled'
            ? '已取消'
            : '暂不可用';
        busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('天枢 · 专用只读 QA')),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('仅验证独立临时主机。不会打开模型、启动正式主机或保存令牌。'),
              const SizedBox(height: 16),
              Text(state, key: const Key('qa-state')),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: busy
                    ? null
                    : () => action(() => controller.authorize(explicit: true)),
                child: const Text('选择临时测试令牌（仅本次）'),
              ),
              OutlinedButton(
                onPressed: busy || !controller.authorized
                    ? null
                    : () => action(() => controller.check(explicit: true)),
                child: const Text('检查只读可用性'),
              ),
              TextButton(
                onPressed: () => action(() async {
                  await controller.cancel();
                  return 'cancelled';
                }),
                child: const Text('取消并清除授权'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
