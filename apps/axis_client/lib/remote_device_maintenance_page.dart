// Product-gated native maintenance preview. Flutter displays only bounded
// metadata. All exact Keychain references, identity proofs and CAS writes stay
// native. There is no bulk cleanup, arbitrary selector, retry or V1 fallback.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'remote_contract.dart';
import 'remote_invitation_v2.dart';

typedef RemoteMaintenanceCall = Future<Object?> Function(
  String,
  Map<String, Object?>,
);
const _max = 9007199254740991;
final _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);
bool _handle(Object? value) =>
    value is String && value.length == 36 && _uuid.hasMatch(value);
bool _number(Object? value, {int min = 0, int max = _max}) =>
    value is int && value >= min && value <= max;
bool _gen(Object? value) => value == null || _number(value, min: 1);
Never _invalid() => throw const FormatException('Invalid maintenance result');
Map<String, dynamic> _map(Object? raw, Set<String> keys) {
  if (raw is! Map ||
      raw.length != keys.length ||
      !raw.keys.every(keys.contains)) {
    _invalid();
  }
  return Map<String, dynamic>.from(raw);
}

final class _Identity {
  const _Identity(this.handle, this.scope, this.actor, this.generation);
  final String handle, actor;
  final RemoteScope scope;
  final int? generation;
  factory _Identity.parse(Map<String, dynamic> m, String generationKey) {
    if (!_handle(m['handle']) ||
        !isRemoteActorId(m['actorId']) ||
        !_gen(m[generationKey])) {
      _invalid();
    }
    return _Identity(
      m['handle'] as String,
      RemoteScope.fromJson(_map(m['scope'], RemoteV2WireValues.scopeKeys)),
      m['actorId'] as String,
      m[generationKey] as int?,
    );
  }
  bool same(_Identity o) =>
      handle == o.handle &&
      scope == o.scope &&
      actor == o.actor &&
      generation == o.generation;
}

final class _OldGeneration {
  const _OldGeneration(this.value, this.issued);
  final int value, issued;
}

final class _Recovery {
  const _Recovery(this.id, this.name, this.created, this.issued, this.expires);
  final _Identity id;
  final String name;
  final int created, issued, expires;
  factory _Recovery.parse(Map<String, dynamic> m, int now) {
    final id = _Identity.parse(m, 'generation');
    if (m['name'] is! String ||
        !RemoteV2WireValues.name(m['name'] as String) ||
        !_number(m['actorCreatedAt']) ||
        !_number(m['credentialIssuedAt']) ||
        !_number(m['expiresAt'])) {
      _invalid();
    }
    final created = m['actorCreatedAt'] as int,
        issued = m['credentialIssuedAt'] as int,
        expires = m['expiresAt'] as int;
    if (created > issued ||
        issued > now ||
        expires <= now ||
        expires - issued != 86400000) {
      _invalid();
    }
    return _Recovery(id, m['name'] as String, created, issued, expires);
  }
  bool same(_Recovery o) =>
      id.same(o.id) &&
      name == o.name &&
      created == o.created &&
      issued == o.issued &&
      expires == o.expires;
}

enum _Phase { choose, listed, cleanupReady, recoveryReady, finished }

class RemoteDeviceMaintenancePage extends StatefulWidget {
  const RemoteDeviceMaintenancePage({
    super.key,
    required this.english,
    required this.call,
    required this.now,
  });
  final bool english;
  final RemoteMaintenanceCall call;
  final int Function() now;
  @override
  State<RemoteDeviceMaintenancePage> createState() =>
      _RemoteDeviceMaintenancePageState();
}

class _RemoteDeviceMaintenancePageState
    extends State<RemoteDeviceMaintenancePage>
    with WidgetsBindingObserver {
  _Phase _phase = _Phase.choose;
  _Identity? _identity;
  _Recovery? _recovery;
  _OldGeneration? _target;
  List<_OldGeneration> _obsolete = const [];
  int? _free;
  String? _activeHandle, _notice;
  bool _busy = false, _foreground = true;
  int _epoch = 0;
  bool get _canAct => mounted && _foreground && !_busy;
  bool _current(int epoch) => mounted && epoch == _epoch;
  String tr(String zh, String en) => widget.english ? en : zh;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  Future<void> _close(String? h) async {
    if (!_handle(h)) return;
    try {
      await widget
          .call('close', {'handle': h})
          .timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  void _reset({String? notice}) {
    final h = _activeHandle;
    _epoch++;
    setState(() {
      _identity = null;
      _recovery = null;
      _target = null;
      _obsolete = const [];
      _free = null;
      _activeHandle = null;
      _notice = notice;
      _busy = false;
      _phase = _Phase.choose;
    });
    if (h != null) unawaited(_close(h));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      setState(() => _foreground = true);
      return;
    }
    setState(() => _foreground = false);
    if (state != AppLifecycleState.inactive) {
      _reset(
        notice: tr(
          '已离开应用，请重新检查授权。',
          'Left the app. Inspect authorization again.',
        ),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _epoch++;
    unawaited(_close(_activeHandle));
    super.dispose();
  }

  Future<void> _run(
    String method,
    Map<String, Object?> args,
    void Function(Object?) accept, {
    bool mutation = false,
  }) async {
    if (!_canAct) return;
    final epoch = ++_epoch;
    setState(() {
      _busy = true;
      _notice = null;
    });
    Future<Object?>? pending;
    try {
      pending = widget.call(method, args);
      final raw = await pending.timeout(const Duration(seconds: 35));
      if (!_current(epoch) || !_foreground) {
        if (raw is Map && _handle(raw['handle'])) {
          unawaited(_close(raw['handle'] as String));
        }
        if (_current(epoch)) _reset(notice: _failure(mutation));
        return;
      }
      if (raw is Map && _handle(raw['handle']) && _activeHandle == null) {
        _activeHandle = raw['handle'] as String;
      }
      setState(() => accept(raw));
    } catch (e) {
      if (e is TimeoutException && pending != null) {
        unawaited(
          pending.then<void>((r) {
            if (r is Map && _handle(r['handle'])) {
              unawaited(_close(r['handle'] as String));
            }
          }, onError: (Object _) {}),
        );
      }
      if (_current(epoch)) _reset(notice: _failure(mutation));
    } finally {
      if (_current(epoch)) setState(() => _busy = false);
    }
  }

  String _failure(bool mutation) => mutation
      ? tr(
          '操作结果尚未确认。请重新查看本机授权状态，不要重复清理或恢复。',
          'Outcome unconfirmed. Inspect authorization again; do not repeat cleanup or recovery.',
        )
      : tr(
          '暂无法核对授权。请保持手机解锁并检查可信 Mac；不改变现有记录。',
          'Unable to verify authorization. Keep your phone unlocked and check your trusted Mac; existing records were not changed.',
        );
  Future<void> _list() async => _run('maintenanceList', const {}, (raw) {
    final m = _map(raw, {
          'handle',
          'scope',
          'actorId',
          'currentGeneration',
          'storedCount',
          'freeSlots',
          'obsolete',
          'status',
        }),
        id = _Identity.parse(m, 'currentGeneration');
    if (m['status'] != 'listed' ||
        !_number(m['storedCount'], min: 1, max: 8) ||
        !_number(m['freeSlots'], max: 7) ||
        (m['storedCount'] as int) + (m['freeSlots'] as int) != 8 ||
        m['obsolete'] is! List) {
      _invalid();
    }
    final values = m['obsolete'] as List;
    if (values.length > (m['storedCount'] as int) - 1 ||
        (id.generation == null && values.isNotEmpty)) {
      _invalid();
    }
    final entries = <_OldGeneration>[], seen = <int>{};
    for (final v in values) {
      final row = _map(v, {'generation', 'credentialIssuedAt'});
      if (!_number(row['generation'], min: 1) ||
          !_number(row['credentialIssuedAt']) ||
          (row['generation'] as int) >= id.generation! ||
          !seen.add(row['generation'] as int)) {
        _invalid();
      }
      entries.add(
        _OldGeneration(
          row['generation'] as int,
          row['credentialIssuedAt'] as int,
        ),
      );
    }
    entries.sort((a, b) => a.value.compareTo(b.value));
    _identity = id;
    _activeHandle = id.handle;
    _free = m['freeSlots'] as int;
    _obsolete = List.unmodifiable(entries);
    _phase = _Phase.listed;
  });
  Future<void> _plan(_OldGeneration target) async {
    final id = _identity;
    if (!_canAct ||
        id == null ||
        _phase != _Phase.listed ||
        !_obsolete.contains(target)) {
      return;
    }
    await _run(
      'maintenancePlan',
      {'handle': id.handle, 'generation': target.value},
      (raw) {
        final m = _map(raw, {
              'handle',
              'scope',
              'actorId',
              'currentGeneration',
              'targetGeneration',
              'targetIssuedAt',
              'freeSlotsAfter',
              'status',
            }),
            next = _Identity.parse(m, 'currentGeneration');
        if (!id.same(next) ||
            m['status'] != 'cleanup_ready' ||
            m['targetGeneration'] != target.value ||
            m['targetIssuedAt'] != target.issued ||
            !_number(m['freeSlotsAfter'], min: 1, max: 7) ||
            m['freeSlotsAfter'] != _free! + 1) {
          _invalid();
        }
        _target = target;
        _phase = _Phase.cleanupReady;
      },
    );
  }

  Future<void> _cleanup() async {
    final id = _identity, target = _target;
    if (!_canAct ||
        id == null ||
        target == null ||
        _phase != _Phase.cleanupReady) {
      return;
    }
    await _run('maintenanceConfirm', {'handle': id.handle, 'confirmed': true}, (
      raw,
    ) {
      final m = _map(raw, {
            'handle',
            'scope',
            'actorId',
            'currentGeneration',
            'targetGeneration',
            'result',
            'freeSlots',
            'status',
          }),
          next = _Identity.parse(m, 'currentGeneration');
      if (!id.same(next) ||
          m['status'] != 'cleanup_verified' ||
          m['targetGeneration'] != target.value ||
          !['deleted', 'already_absent'].contains(m['result']) ||
          m['freeSlots'] != _free! + 1) {
        _invalid();
      }
      _activeHandle = null;
      _phase = _Phase.finished;
      _notice = m['result'] == 'deleted'
          ? tr(
              '已确认清理指定旧授权，当前授权保留。',
              'Selected obsolete authorization removed; current authorization retained.',
            )
          : tr(
              '指定旧授权已不存在，当前授权已核验。',
              'The obsolete authorization was already absent; current authorization verified.',
            );
      _free = m['freeSlots'] as int;
    }, mutation: true);
  }

  Future<void> _preview() async => _run('recoveryPreview', const {}, (raw) {
    final m = _map(raw, {
      'handle',
      'scope',
      'actorId',
      'name',
      'actorCreatedAt',
      'credentialIssuedAt',
      'expiresAt',
      'generation',
      'status',
    });
    if (m['status'] != 'recovery_ready') _invalid();
    final r = _Recovery.parse(m, widget.now());
    _recovery = r;
    _identity = r.id;
    _activeHandle = r.id.handle;
    _phase = _Phase.recoveryReady;
  });
  Future<void> _recover() async {
    final r = _recovery;
    if (!_canAct || r == null || _phase != _Phase.recoveryReady) return;
    await _run('recoveryConfirm', {'handle': r.id.handle, 'confirmed': true}, (
      raw,
    ) {
      final m = _map(raw, {
        'handle',
        'scope',
        'actorId',
        'name',
        'actorCreatedAt',
        'credentialIssuedAt',
        'expiresAt',
        'generation',
        'status',
        'saved',
      });
      if (m['status'] != 'recovered' ||
          m['saved'] != true ||
          !r.same(_Recovery.parse(m, widget.now()))) {
        _invalid();
      }
      _activeHandle = null;
      _phase = _Phase.finished;
      _notice = tr(
        '同一设备授权已安全恢复，请返回重连。',
        'The same device authorization has been recovered. Return to reconnect.',
      );
    }, mutation: true);
  }

  String _date(int ms) {
    if (ms > 8640000000000000) return '—';
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  Widget _button(String key, String text, VoidCallback action) => FilledButton(
    key: ValueKey(key),
    onPressed: _canAct ? action : null,
    child: Text(text),
  );
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            tr('授权维护', 'Authorization maintenance'),
            style: theme.textTheme.titleLarge,
          ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  Text(
                    tr(
                      '保留当前授权，只处理明确的旧记录。',
                      'Keep the current authorization; act only on explicitly verified old records.',
                    ),
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 16),
                  if (_notice != null) ...[
                    Semantics(liveRegion: true, child: Text(_notice!)),
                    const SizedBox(height: 12),
                  ],
                  if (_busy) ...[
                    const LinearProgressIndicator(),
                    const SizedBox(height: 12),
                  ],
                  if (_phase == _Phase.choose) ...[
                    _button(
                      'v2-maint-list',
                      tr('查看旧授权', 'Inspect obsolete authorizations'),
                      _list,
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      key: const ValueKey('v2-maint-recovery'),
                      onPressed: _canAct ? _preview : null,
                      child: Text(
                        tr('恢复待确认授权', 'Recover unconfirmed authorization'),
                      ),
                    ),
                  ],
                  if (_identity != null)
                    Text(
                      '${_identity!.scope.endpoint}\n${tr('设备记录', 'Device record')} · …${_identity!.actor.substring(_identity!.actor.length - 6)}',
                      style: theme.textTheme.bodySmall,
                    ),
                  if (_phase == _Phase.listed) ...[
                    const SizedBox(height: 12),
                    Text(
                      tr('当前可用空间：$_free / 8', 'Free slots: $_free / 8'),
                      style: theme.textTheme.titleMedium,
                    ),
                    if (_obsolete.isEmpty)
                      Text(
                        tr(
                          '暂无可核实的失效代次。不会处理未知或当前授权。',
                          'No verified obsolete generation is eligible. Unknown and current authorizations are retained.',
                        ),
                      ),
                    for (final old in _obsolete)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          tr(
                            '旧授权 · 第 ${old.value} 代',
                            'Obsolete authorization · generation ${old.value}',
                          ),
                        ),
                        subtitle: Text(_date(old.issued)),
                        trailing: TextButton(
                          key: ValueKey('v2-maint-plan-${old.value}'),
                          onPressed: _canAct ? () => _plan(old) : null,
                          child: Text(tr('核对', 'Review')),
                        ),
                      ),
                  ],
                  if (_phase == _Phase.cleanupReady) ...[
                    const SizedBox(height: 12),
                    Text(
                      tr(
                        '仅清理第 ${_target!.value} 代旧授权',
                        'Remove only obsolete generation ${_target!.value}',
                      ),
                      style: theme.textTheme.titleMedium,
                    ),
                    Text(
                      tr(
                        '当前授权、安装密钥和其他记录不会被清理。',
                        'The current authorization, installation key and all other records are retained.',
                      ),
                    ),
                    const SizedBox(height: 12),
                    _button(
                      'v2-maint-cleanup',
                      tr(
                        '确认清理此旧授权',
                        'Confirm cleanup of this obsolete authorization',
                      ),
                      _cleanup,
                    ),
                  ],
                  if (_phase == _Phase.recoveryReady) ...[
                    const SizedBox(height: 12),
                    Text(
                      tr('恢复原设备授权', 'Recover the same device authorization'),
                      style: theme.textTheme.titleMedium,
                    ),
                    Text(
                      tr(
                        '保持同一设备身份，不新建配对记录。',
                        'Keep the same device identity; do not add a pairing record.',
                      ),
                    ),
                    const SizedBox(height: 12),
                    _button(
                      'v2-maint-confirm-recovery',
                      tr('确认恢复', 'Confirm recovery'),
                      _recover,
                    ),
                  ],
                  if (_phase != _Phase.choose)
                    TextButton(
                      key: const ValueKey('v2-maint-back'),
                      onPressed: _canAct ? () => _reset() : null,
                      child: Text(tr('返回', 'Back')),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
