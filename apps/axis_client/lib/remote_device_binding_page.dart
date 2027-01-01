// Explicit V2 device-binding journey. No bearer, installation key or storage
// selector is accepted from the UI; the native channel owns all authorities.
// Verified authorization is distinct from the explicitly requested read-only
// workbench. No business writes. The entry is hidden unless the build admits it.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'remote_contract.dart';
import 'remote_device_maintenance_page.dart';
import 'remote_invitation_v2.dart';
import 'remote_readonly_workbench.dart';

abstract interface class RemoteBindingNative {
  Future<bool> available();
  Future<bool> maintenanceAvailable();
  Future<Object?> call(String method, Map<String, Object?> arguments);
  Future<String?> scan({required bool english});
  Future<void> cancelScan();
}

final class NativeRemoteBinding implements RemoteBindingNative {
  const NativeRemoteBinding();
  static const _channel = MethodChannel('axis/remote-enrollment-v2');
  static const _qr = MethodChannel('axis/remote-qr-scan');
  @override
  Future<bool> available() async {
    try {
      final result = await call('availability', const {});
      return result is Map && result.length == 1 && result['enabled'] == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> maintenanceAvailable() async {
    try {
      final result = await call('maintenanceAvailability', const {});
      return result is Map && result.length == 1 && result['enabled'] == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Object?> call(String method, Map<String, Object?> arguments) =>
      _channel.invokeMethod<Object?>(method, arguments);
  @override
  Future<String?> scan({required bool english}) =>
      _qr.invokeMethod<String>('scan', {'english': english});
  @override
  Future<void> cancelScan() => _qr.invokeMethod<void>('cancel');
}

const _ttl = 86400000;
const _maxTime = 9007199254740991;
final _handlePattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);
bool _validHandle(Object? v) =>
    v is String && v.length == 36 && _handlePattern.hasMatch(v);
Map<String, dynamic> _object(Object? value, Set<String> keys) {
  if (value is! Map ||
      value.length != keys.length ||
      !value.keys.every(keys.contains)) {
    throw const FormatException('Invalid authorization response');
  }
  return Map<String, dynamic>.from(value);
}

RemoteScope _scope(Object? raw) =>
    RemoteScope.fromJson(_object(raw, RemoteV2WireValues.scopeKeys));
bool _time(Object? v) => v is int && v >= 0 && v <= _maxTime;
bool _generation(Object? v) => v == null || v is int && v > 0 && v <= _maxTime;
String _handle(Map<String, dynamic> m) {
  if (!_validHandle(m['handle'])) throw const FormatException('Invalid handle');
  return m['handle'] as String;
}

final class _Selection {
  const _Selection({
    required this.handle,
    required this.scope,
    required this.actor,
    required this.created,
    required this.issued,
    required this.expires,
    required this.generation,
  });
  final String handle, actor;
  final RemoteScope scope;
  final int created, issued, expires;
  final int? generation;
  factory _Selection.parse(Map<String, dynamic> m, {required String handle}) {
    if (!isRemoteActorId(m['actorId']) ||
        !_time(m['actorCreatedAt']) ||
        !_time(m['credentialIssuedAt']) ||
        !_time(m['expiresAt']) ||
        !_generation(m['generation'])) {
      throw const FormatException('Invalid device metadata');
    }
    final created = m['actorCreatedAt'] as int,
        issued = m['credentialIssuedAt'] as int,
        expires = m['expiresAt'] as int;
    if (created > issued || expires - issued != _ttl) {
      throw const FormatException('Invalid credential time');
    }
    return _Selection(
      handle: handle,
      scope: _scope(m['scope']),
      actor: m['actorId'] as String,
      created: created,
      issued: issued,
      expires: expires,
      generation: m['generation'] as int?,
    );
  }
  bool sameIdentity(_Selection other) =>
      actor == other.actor && scope == other.scope && created == other.created;
  bool sameGeneration(_Selection other) =>
      sameIdentity(other) &&
      issued == other.issued &&
      expires == other.expires &&
      generation == other.generation;
}

enum _BindingPhase {
  choose,
  invitation,
  confirmEnroll,
  reconnectReady,
  renewalRequired,
  remember,
  verified,
}

class RemoteDeviceBindingPage extends StatefulWidget {
  const RemoteDeviceBindingPage({
    super.key,
    required this.english,
    required this.native,
    required this.initialName,
    required this.now,
  });
  final bool english;
  final RemoteBindingNative native;
  final String initialName;
  final int Function() now;
  @override
  State<RemoteDeviceBindingPage> createState() =>
      _RemoteDeviceBindingPageState();
}

class _RemoteDeviceBindingPageState extends State<RemoteDeviceBindingPage>
    with WidgetsBindingObserver {
  late final _name = TextEditingController(text: widget.initialName);
  final _invitation = TextEditingController();
  _BindingPhase _phase = _BindingPhase.choose;
  String? _handle, _notice;
  RemoteInvitationV2? _candidate;
  RemoteScope? _verifiedInviteScope;
  int? _verifiedInviteExpires;
  _Selection? _selection, _receipt;
  RemoteReadonlyWorkbenchState? _workbench;
  bool _busy = false,
      _scanning = false,
      _foreground = true,
      _newBlocked = false;
  int _epoch = 0;
  bool _maintenanceAvailable = false;
  String tr(String zh, String en) => widget.english ? en : zh;
  bool get _canAct => mounted && !_busy && _foreground;
  bool _current(int e) => mounted && _epoch == e;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadMaintenanceAvailability());
  }

  Future<void> _loadMaintenanceAvailability() async {
    try {
      final enabled = await widget.native.maintenanceAvailable();
      if (mounted) setState(() => _maintenanceAvailable = enabled);
    } catch (_) {}
  }

  Future<void> _openMaintenance() async {
    if (!_canAct || _activeBinding() || !_maintenanceAvailable) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => RemoteDeviceMaintenancePage(
          english: widget.english,
          call: widget.native.call,
          now: widget.now,
        ),
      ),
    );
  }

  bool _activeBinding() => _phase != _BindingPhase.choose || _handle != null;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      setState(() => _foreground = true);
      return;
    }
    setState(() => _foreground = false);
    if (state == AppLifecycleState.inactive) return;
    _reset(
      notice: tr(
        '已离开应用。请手动重新检查授权。',
        'Left the app. Check authorization again explicitly.',
      ),
    );
  }

  Future<void> _close(String? handle) async {
    if (handle == null || !_validHandle(handle)) return;
    try {
      await widget.native
          .call('close', {'handle': handle})
          .timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  Future<void> _cancelScan() async {
    try {
      await widget.native.cancelScan().timeout(const Duration(seconds: 2));
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _epoch++;
    unawaited(_close(_handle));
    if (_scanning) unawaited(_cancelScan());
    _name.dispose();
    _invitation.dispose();
    super.dispose();
  }

  void _reset({String? notice}) {
    final h = _handle;
    final scan = _scanning;
    _epoch++;
    setState(() {
      _handle = null;
      _candidate = null;
      _verifiedInviteScope = null;
      _verifiedInviteExpires = null;
      _selection = null;
      _receipt = null;
      _workbench = null;
      _invitation.clear();
      _phase = _BindingPhase.choose;
      _notice = notice;
      _busy = false;
      _scanning = false;
    });
    if (h != null) unawaited(_close(h));
    if (scan) unawaited(_cancelScan());
  }

  String _message(Object error, {required bool mutation}) {
    final code = error is PlatformException ? error.code : '';
    if (mutation) {
      return tr(
        '操作结果尚未确认。请在 Mac 检查原设备授权，再使用已有授权恢复；不要反复扫码或重复发送。',
        'The result is unconfirmed. Check the original device on Mac, then recover using saved authorization. Do not scan or resubmit repeatedly.',
      );
    }
    return switch (code) {
      'selection_absent' => tr(
        '本机尚未保存长期设备授权。首次使用请在 Mac 生成新邀请。',
        'No saved durable device authorization. Request a new Mac invitation for first use.',
      ),
      'selection_conflict' || 'selection_unconfirmed' => tr(
        '本机授权记录需要核对。请先恢复原授权，勿新增重复设备。',
        'Review the saved authorization. Recover the original rather than adding another device.',
      ),
      'storageProfileUnavailable' || 'storage_profile_unavailable' => tr(
        '当前安装版本尚未启用安全设备授权。',
        'This installation does not have secure device authorization enabled.',
      ),
      'foreground_required' => tr(
        '请保持天枢处于前台并解锁手机。',
        'Keep Axis in the foreground and your phone unlocked.',
      ),
      'renewal_required' => tr(
        '旧会话授权已到期，请重新检查并续期。',
        'The session authorization expired. Check it again and renew.',
      ),
      _ => tr(
        '无法确认设备授权。请检查 Mac 连接或原授权状态。',
        'Could not verify device authorization. Check the Mac connection or original authorization.',
      ),
    };
  }

  Future<void> _perform(
    String method,
    Map<String, Object?> args,
    void Function(Object?) accept, {
    bool mutation = false,
  }) async {
    if (!_canAct) return;
    final e = ++_epoch;
    setState(() {
      _busy = true;
      _notice = null;
    });
    Future<Object?>? pending;
    try {
      pending = widget.native.call(method, args);
      final raw = await pending.timeout(const Duration(seconds: 35));
      if (!_current(e) || !_foreground) {
        if (raw is Map && _validHandle(raw['handle'])) {
          unawaited(_close(raw['handle'] as String));
        }
        if (_current(e)) {
          _reset(
            notice: _message(
              const FormatException('Foreground lost'),
              mutation: mutation,
            ),
          );
        }
        return;
      }
      if (raw is Map && _validHandle(raw['handle']) && _handle == null) {
        _handle = raw['handle'] as String;
      }
      setState(() => accept(raw));
    } catch (error) {
      if (error is TimeoutException && pending != null) {
        unawaited(
          pending.then<void>((raw) {
            if (raw is Map && _validHandle(raw['handle'])) {
              unawaited(_close(raw['handle'] as String));
            }
          }, onError: (Object _) {}),
        );
      }
      if (_current(e)) _reset(notice: _message(error, mutation: mutation));
    } finally {
      if (_current(e)) setState(() => _busy = false);
    }
  }

  void _stage(String raw) {
    final parsed = RemoteInvitationV2.parse(raw);
    if (parsed.mode != 'enroll' ||
        parsed.target != null ||
        !parsed.isLiveAt(widget.now())) {
      throw const FormatException('Invalid invitation');
    }
    _candidate = parsed;
    _invitation.text = raw;
  }

  Future<void> _scan() async {
    if (!_canAct) return;
    final e = ++_epoch;
    setState(() {
      _busy = true;
      _scanning = true;
      _notice = null;
      _candidate = null;
      _invitation.clear();
    });
    try {
      final raw = await widget.native
          .scan(english: widget.english)
          .timeout(const Duration(seconds: 95));
      if (!_current(e) || raw == null) return;
      setState(() => _stage(raw));
    } catch (_) {
      if (_current(e)) {
        await _cancelScan();
        if (_current(e)) {
          setState(
            () => _notice = tr(
              '请扫描 Mac 的新版一次性设备邀请，或手动粘贴。',
              'Scan the new one-time device invitation on Mac, or paste it.',
            ),
          );
        }
      }
    } finally {
      if (_current(e)) {
        setState(() {
          _busy = false;
          _scanning = false;
        });
      }
    }
  }

  Future<void> _prepareEnroll() async {
    if (!_canAct || _newBlocked) return;
    try {
      _stage(_invitation.text);
      if (!RemoteV2WireValues.name(_name.text)) {
        throw const FormatException('Invalid name');
      }
    } catch (_) {
      setState(
        () => _notice = tr(
          '邀请无效或已过期。请核对 Mac 的新设备邀请和名称。',
          'Invalid or expired invitation. Check the new device invitation and name on Mac.',
        ),
      );
      return;
    }
    final candidate = _candidate!, name = _name.text, raw = _invitation.text;
    // The invite code is no longer retained by the text field after dispatch.
    _invitation.clear();
    _candidate = null;
    await _perform(
      'prepare',
      {'invitationJson': raw, 'name': name, 'timeoutMs': 10000},
      (value) {
        final m = _object(value, {
          'handle',
          'scope',
          'mode',
          'name',
          'expiresAt',
        });
        if (_scope(m['scope']) != candidate.scope ||
            m['mode'] != 'enroll' ||
            m['name'] != name ||
            m['expiresAt'] != candidate.expiresAt ||
            !candidate.isLiveAt(widget.now())) {
          throw const FormatException('Unverified invite');
        }
        _handle = _handleOf(m);
        _verifiedInviteScope = candidate.scope;
        _verifiedInviteExpires = candidate.expiresAt;
        _phase = _BindingPhase.confirmEnroll;
      },
    );
  }

  // Native response handles are independently parsed; never supplied by text.
  String _handleOf(Map<String, dynamic> m) => _handleValue(m);
  Future<void> _confirmEnroll() async {
    if (!_canAct ||
        _phase != _BindingPhase.confirmEnroll ||
        _handle == null ||
        _verifiedInviteScope == null ||
        _verifiedInviteExpires == null) {
      return;
    }
    final scope = _verifiedInviteScope!,
        expires = _verifiedInviteExpires!,
        h = _handle!;
    if (expires <= widget.now() || expires - widget.now() > 300000) {
      _reset(notice: tr('邀请已过期。', 'Invitation expired.'));
      return;
    }
    _newBlocked = true;
    await _perform(
      'confirm',
      {
        'handle': h,
        'confirmed': true,
        'permitNewKey': true,
        'timeoutMs': 15000,
      },
      (raw) {
        final m = _object(raw, {
          'handle',
          'scope',
          'actorId',
          'name',
          'actorCreatedAt',
          'credentialIssuedAt',
          'expiresAt',
          'saved',
        });
        if (_handleOf(m) != h ||
            m['saved'] != false ||
            m['name'] != _name.text) {
          throw const FormatException('Unverified enrollment');
        }
        final r = _Selection.parse({...m, 'generation': null}, handle: h);
        if (r.scope != scope ||
            r.issued != r.created ||
            r.issued > widget.now() ||
            r.expires <= widget.now()) {
          throw const FormatException('Unverified enrollment');
        }
        _receipt = r;
        _verifiedInviteScope = null;
        _verifiedInviteExpires = null;
        _phase = _BindingPhase.remember;
      },
      mutation: true,
    );
  }

  Future<void> _prepareReconnect() async =>
      _perform('prepareReconnect', const {}, (raw) {
        final m = _object(raw, {
          'handle',
          'scope',
          'actorId',
          'actorCreatedAt',
          'credentialIssuedAt',
          'expiresAt',
          'generation',
          'status',
        });
        final h = _handleOf(m), r = _Selection.parse(m, handle: h);
        if (!['ready', 'renewal_required'].contains(m['status']) ||
            r.issued > widget.now()) {
          throw const FormatException('Unverified selection');
        }
        _handle = h;
        _selection = r;
        _phase = m['status'] == 'renewal_required' || r.expires <= widget.now()
            ? _BindingPhase.renewalRequired
            : _BindingPhase.reconnectReady;
      });
  Future<void> _reconnect() async {
    final old = _selection;
    if (!_canAct || old == null || _phase != _BindingPhase.reconnectReady) {
      return;
    }
    await _perform('reconnect', {'handle': old.handle, 'timeoutMs': 12000}, (
      raw,
    ) {
      final m = _object(raw, {
        'handle',
        'scope',
        'actorId',
        'name',
        'actorCreatedAt',
        'credentialIssuedAt',
        'expiresAt',
        'generation',
        'saved',
        'status',
      });
      final r = _Selection.parse(m, handle: _handleOf(m));
      if (r.handle != old.handle ||
          !r.sameGeneration(old) ||
          r.expires <= widget.now() ||
          m['saved'] != true ||
          m['status'] != 'verified') {
        throw const FormatException('Unverified reconnect');
      }
      _receipt = r;
      _phase = _BindingPhase.verified;
    });
  }

  Future<void> _renew() async {
    final old = _selection;
    if (!_canAct || old == null || _phase != _BindingPhase.renewalRequired) {
      return;
    }
    await _perform(
      'renew',
      {'handle': old.handle, 'confirmed': true, 'timeoutMs': 20000},
      (raw) {
        final m = _object(raw, {
          'handle',
          'scope',
          'actorId',
          'name',
          'actorCreatedAt',
          'credentialIssuedAt',
          'expiresAt',
          'generation',
          'saved',
          'status',
        });
        final r = _Selection.parse(m, handle: _handleOf(m));
        if (r.handle != old.handle ||
            !r.sameIdentity(old) ||
            r.issued < old.issued ||
            r.issued > widget.now() ||
            r.expires <= widget.now() ||
            r.generation == null ||
            (old.generation != null && r.generation! <= old.generation!) ||
            m['saved'] != false ||
            m['status'] != 'renewed_unstored') {
          throw const FormatException('Unverified renewal');
        }
        _receipt = r;
        _phase = _BindingPhase.remember;
      },
      mutation: true,
    );
  }

  Future<void> _save() async {
    final r = _receipt;
    if (!_canAct ||
        r == null ||
        _phase != _BindingPhase.remember ||
        r.expires <= widget.now()) {
      return;
    }
    await _perform('save', {'handle': r.handle, 'confirmed': true}, (raw) {
      final m = _object(raw, {
        'scope',
        'actorId',
        'fingerprint',
        'actorCreatedAt',
        'credentialIssuedAt',
        'slot',
        'generation',
        'saved',
      });
      if (m['saved'] != true ||
          _scope(m['scope']) != r.scope ||
          m['actorId'] != r.actor ||
          m['actorCreatedAt'] != r.created ||
          m['credentialIssuedAt'] != r.issued ||
          m['generation'] != r.generation ||
          !RemoteV2WireValues.matches(
            RemoteV2WireValues.hex,
            m['fingerprint'],
          ) ||
          m['slot'] is! int ||
          (m['slot'] as int) < 0 ||
          (m['slot'] as int) >= 8) {
        throw const FormatException('Unverified save');
      }
      _handle = null;
      _phase = _BindingPhase.verified;
    }, mutation: true);
  }

  Object? _boundWorkbenchBody(Object? raw, _Selection selected, String field) {
    final envelope = _object(raw, {
      'handle',
      'scope',
      'actorId',
      'generation',
      field,
    });
    if (_handleOf(envelope) != selected.handle ||
        _scope(envelope['scope']) != selected.scope ||
        envelope['actorId'] != selected.actor ||
        envelope['generation'] != selected.generation ||
        selected.expires <= widget.now()) {
      throw const FormatException('Unverified workbench identity');
    }
    return envelope[field];
  }

  Future<void> _readWorkbench([String? sessionId]) async {
    final selected = _receipt;
    if (!_canAct ||
        _phase != _BindingPhase.verified ||
        _handle == null ||
        selected == null) {
      return;
    }
    if (selected.expires <= widget.now()) {
      _reset(
        notice: tr(
          '授权到期，请重新检查并续期。',
          'Authorization expired. Check it again and renew.',
        ),
      );
      return;
    }
    await _perform(
      'workbenchState',
      {'handle': selected.handle, 'sessionId': sessionId, 'timeoutMs': 15000},
      (raw) {
        _workbench = RemoteReadonlyWorkbenchState.parse(
          _boundWorkbenchBody(raw, selected, 'state'),
          actor: selected.actor,
          requested: sessionId,
          prior: _workbench,
        );
      },
    );
  }

  Future<void> _olderWorkbench() async {
    final selected = _receipt, prior = _workbench;
    if (!_canAct ||
        _handle == null ||
        selected == null ||
        prior == null ||
        !prior.hasOlder ||
        prior.selected == null ||
        prior.cursor == null ||
        prior.messages.length >= 300) {
      return;
    }
    final sid = prior.selected!,
        before = prior.cursor!,
        limit = (300 - prior.messages.length).clamp(1, 50);
    await _perform(
      'workbenchHistory',
      {
        'handle': selected.handle,
        'sessionId': sid,
        'beforeSeq': before,
        'limit': limit,
        'timeoutMs': 15000,
      },
      (raw) {
        _workbench = prior.prependHistory(
          _boundWorkbenchBody(raw, selected, 'history'),
          sessionId: sid,
          beforeSeq: before,
          limit: limit,
        );
      },
    );
  }

  Widget _action(String key, String text, VoidCallback onPressed) =>
      FilledButton(
        key: ValueKey(key),
        onPressed: _canAct ? onPressed : null,
        child: Text(text),
      );
  Widget _device(_Selection selection) => Text(
    '${selection.scope.endpoint}\n${tr('设备记录', 'Device record')} · …${selection.actor.substring(selection.actor.length - 6)}',
  );
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _workbench == null
                ? tr('设备授权', 'Device authorization')
                : tr('远程工作台', 'Remote workbench'),
            style: theme.textTheme.titleLarge,
          ),
          actions: [
            if (_workbench != null)
              IconButton(
                key: const ValueKey('v2-workbench-disconnect'),
                tooltip: tr('断开连接', 'Disconnect'),
                onPressed: _canAct
                    ? () {
                        _reset();
                        Navigator.of(context).pop();
                      }
                    : null,
                icon: const Icon(Icons.link_off),
              ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  if (_workbench == null) ...[
                    Text(
                      tr(
                        '绑定一次，按需安全续期',
                        'Bind once, renew securely when needed',
                      ),
                      style: theme.textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      tr(
                        '在可信局域网使用同一设备身份。短期会话授权仍会到期，Mac 可以随时停用续期或撤销设备。',
                        'Keep the same device identity on a trusted local network. Session authorizations expire; Mac can disable renewal or revoke a device.',
                      ),
                    ),
                  ],
                  if (_notice != null) ...[
                    const SizedBox(height: 12),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        _notice!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  ],
                  if (_busy) ...[
                    const SizedBox(height: 12),
                    const LinearProgressIndicator(),
                  ],
                  if (_workbench == null) const SizedBox(height: 20),
                  if (_phase == _BindingPhase.choose) ...[
                    _action(
                      'v2-check-saved',
                      tr('检查已有授权', 'Check saved authorization'),
                      _prepareReconnect,
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      key: const ValueKey('v2-new-device'),
                      onPressed: _canAct && !_newBlocked
                          ? () => setState(() {
                              _phase = _BindingPhase.invitation;
                              _notice = null;
                            })
                          : null,
                      child: Text(
                        tr('首次绑定设备', 'Bind device for the first time'),
                      ),
                    ),
                  ],
                  if (_phase == _BindingPhase.choose && _maintenanceAvailable)
                    TextButton.icon(
                      key: const ValueKey('v2-maintenance-open'),
                      onPressed: _canAct ? _openMaintenance : null,
                      icon: const Icon(Icons.settings_outlined),
                      label: Text(tr('授权维护', 'Authorization maintenance')),
                    ),
                  if (_phase == _BindingPhase.invitation) ...[
                    Text(
                      tr(
                        '在 Mac 的手机与设备设置中生成新版一次性邀请。',
                        'Generate a new one-time invitation in Phone & devices on Mac.',
                      ),
                    ),
                    const SizedBox(height: 12),
                    _action(
                      'v2-scan',
                      tr('扫描邀请二维码', 'Scan invitation QR'),
                      _scan,
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const ValueKey('v2-invitation'),
                      controller: _invitation,
                      enabled: _canAct,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: InputDecoration(
                        labelText: tr('或粘贴邀请', 'Or paste invitation'),
                      ),
                    ),
                    TextField(
                      key: const ValueKey('v2-name'),
                      controller: _name,
                      enabled: _canAct,
                      decoration: InputDecoration(
                        labelText: tr('设备名称', 'Device name'),
                      ),
                    ),
                    if (_candidate != null) Text(_candidate!.scope.endpoint),
                    const SizedBox(height: 12),
                    _action(
                      'v2-prepare-enroll',
                      tr('检查邀请与主机身份', 'Check invitation and host identity'),
                      _prepareEnroll,
                    ),
                  ],
                  if (_phase == _BindingPhase.confirmEnroll) ...[
                    Text(
                      tr(
                        '确认首次绑定此可信 Mac，并在此手机创建设备安装密钥。',
                        'Confirm binding this trusted Mac and creating a device installation key on this phone.',
                      ),
                    ),
                    Text(_verifiedInviteScope!.endpoint),
                    const SizedBox(height: 12),
                    _action(
                      'v2-confirm-enroll',
                      tr('确认绑定', 'Confirm binding'),
                      _confirmEnroll,
                    ),
                  ],
                  if (_phase == _BindingPhase.reconnectReady) ...[
                    _device(_selection!),
                    const SizedBox(height: 12),
                    _action(
                      'v2-reconnect',
                      tr('验证已有授权', 'Verify saved authorization'),
                      _reconnect,
                    ),
                  ],
                  if (_phase == _BindingPhase.renewalRequired) ...[
                    _device(_selection!),
                    const SizedBox(height: 12),
                    Text(
                      tr(
                        '短期授权已过期。若 Mac 已允许此设备续期，将安全换发新授权，不新增设备。',
                        'The session authorization expired. If Mac allowed this device to renew, obtain a new authorization without adding a device.',
                      ),
                    ),
                    _action('v2-renew', tr('确认续期', 'Confirm renewal'), _renew),
                  ],
                  if (_phase == _BindingPhase.remember) ...[
                    _device(_receipt!),
                    const SizedBox(height: 12),
                    Text(
                      tr(
                        '主机已验证授权，但尚未保存。请选择是否在此手机安全保存，以便下次恢复。',
                        'The host verified the authorization, but it is not saved. Choose whether to save it securely on this phone for later recovery.',
                      ),
                    ),
                    _action(
                      'v2-save',
                      tr('保存此设备授权', 'Save this device authorization'),
                      _save,
                    ),
                  ],
                  if (_phase == _BindingPhase.verified) ...[
                    if (_workbench == null) ...[
                      _device(_receipt!),
                      const SizedBox(height: 12),
                      Text(
                        tr(
                          '设备授权已验证并保存。此入口尚未连接远程工作台。',
                          'Device authorization verified and saved. This entry does not yet connect the remote workbench.',
                        ),
                        key: const ValueKey('v2-verified'),
                      ),
                      if (_handle != null)
                        _action(
                          'v2-workbench-open',
                          tr(
                            '查看远程工作台（只读）',
                            'View remote workbench (read only)',
                          ),
                          _readWorkbench,
                        ),
                      if (_handle == null)
                        TextButton(
                          key: const ValueKey('v2-recheck-after-save'),
                          onPressed: _canAct ? () => _reset() : null,
                          child: Text(
                            tr('重新验证并查看工作台', 'Recheck to view workbench'),
                          ),
                        ),
                      _action('v2-check-again', tr('完成', 'Done'), () {
                        _reset();
                        Navigator.of(context).pop();
                      }),
                    ] else ...[
                      Row(
                        children: [
                          Icon(
                            Icons.verified_user_outlined,
                            size: 16,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              tr('设备已验证 · 只读授权', 'Device verified · read only'),
                              key: const ValueKey('v2-verified'),
                              style: theme.textTheme.labelMedium,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      RemoteReadonlyWorkbenchView(
                        english: widget.english,
                        state: _workbench!,
                        busy: !_canAct,
                        onSession: _readWorkbench,
                        onRefresh: () => _readWorkbench(_workbench!.selected),
                        onOlder: _olderWorkbench,
                      ),
                    ],
                  ],
                  if (_phase != _BindingPhase.choose &&
                      _phase != _BindingPhase.verified)
                    TextButton(
                      key: const ValueKey('v2-cancel'),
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

// Separate helper name avoids collision with the state field.
String _handleValue(Map<String, dynamic> m) => _handle(m);
