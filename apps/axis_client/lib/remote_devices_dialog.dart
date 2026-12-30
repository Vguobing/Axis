// Mac administrator's explicit private-LAN device controls. Opening this
// dialog only reads host state. Never starts a listener or issues an invite
// automatically. The invite stays hidden unless the administrator explicitly
// shows a short-lived local QR for their trusted phone.
import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'axis_api.dart';
import 'remote_contract.dart';

Future<void> showRemoteDevicesDialog({
  required BuildContext context,
  required AxisApi api,
  required bool english,
  bool Function()? isCurrent,
}) => showDialog<void>(
  context: context,
  barrierDismissible: true,
  builder: (_) =>
      AxisRemoteDevicesDialog(api: api, english: english, isCurrent: isCurrent),
);

class AxisRemoteDevicesDialog extends StatefulWidget {
  const AxisRemoteDevicesDialog({
    super.key,
    required this.api,
    required this.english,
    this.isCurrent,
    this.nowMillis,
  });

  final AxisApi api;
  final bool english;
  // The caller may also bind this dialog to its current authenticated UI
  // session; an invalidated dialog cannot submit or display late responses.
  final bool Function()? isCurrent;
  final int Function()? nowMillis;

  @override
  State<AxisRemoteDevicesDialog> createState() =>
      _AxisRemoteDevicesDialogState();
}

final class _InterfaceChoice {
  const _InterfaceChoice(this.name, this.address);
  final String name, address;
  String get id => '$name|$address';
  String get label => '$name · $address';
}

final class _DeviceRow {
  const _DeviceRow(
    this.id,
    this.name,
    this.createdAt,
    this.expiresAt,
    this.revoked,
  );
  final String id, name;
  final int createdAt, expiresAt;
  final bool revoked;
  String get suffix => id.substring(id.length - 6);
}

final class _ListenerStatus {
  const _ListenerStatus(
    this.state, {
    this.reason,
    this.address,
    this.port,
    this.scope,
  });
  final String state;
  final String? reason, address;
  final int? port;
  final RemoteScope? scope;

  static _ListenerStatus parse(Json data) {
    final state = data['state'];
    if (state == 'closed') {
      if (data['reason'] is! String) {
        throw const FormatException('remote status');
      }
      return _ListenerStatus('closed', reason: data['reason'] as String);
    }
    if (!const ['starting', 'active', 'stopping'].contains(state) ||
        data['interfaceName'] is! String ||
        data['address'] is! String ||
        data['port'] is! int) {
      throw const FormatException('remote status');
    }
    final address = data['address'] as String;
    final port = data['port'] as int;
    // Reuse strict RFC1918 endpoint contract even for transitional states.
    final binding = RemoteScope.fromJson({
      'endpoint': 'https://$address:$port',
      'tlsFingerprint': 'a' * 64,
      'runtimeId': 'a' * 64,
      'journalId': 'a' * 64,
    });
    RemoteScope? scope;
    if (state == 'active') {
      final raw = data['scope'];
      if (raw is! Json) throw const FormatException('remote scope');
      scope = RemoteScope.fromJson(raw);
      if (scope.host != binding.host || scope.port != binding.port) {
        throw const FormatException('remote binding');
      }
    }
    return _ListenerStatus(
      state as String,
      address: address,
      port: port,
      scope: scope,
      reason: data['reason'] is String ? data['reason'] as String : null,
    );
  }
}

class _AxisRemoteDevicesDialogState extends State<AxisRemoteDevicesDialog>
    with WidgetsBindingObserver {
  final _feedback = GlobalKey();
  final _port = TextEditingController(text: '8799');
  final _portFocus = FocusNode(debugLabel: 'Remote listener port');
  _ListenerStatus? _status;
  int? _checkedAt;
  List<_InterfaceChoice> _interfaces = const [];
  List<_DeviceRow> _devices = const [];
  int? _deviceStatusTime;
  String? _chosen;
  RemoteInvitation? _invitation;
  Timer? _tick, _qrExpiry;
  static const _qrRenderer = MethodChannel('axis/remote-qr-render');
  ui.Image? _qrImage;
  ModalRoute<dynamic>? _route;
  int _qrGeneration = 0, _qrCheckTicks = 0;
  bool _foreground = true, _qrChecking = false, _newDevice = false;
  bool get _qrSupported => defaultTargetPlatform == TargetPlatform.macOS;
  bool get _qrVisibleContext =>
      mounted && _foreground && _newDevice && (_route?.isCurrent ?? true);
  bool _qrBindingCurrent(RemoteInvitation invite, int generation) =>
      _qrGeneration == generation &&
      _qrVisibleContext &&
      _current &&
      _fresh &&
      _status?.state == 'active' &&
      _status?.scope == invite.scope &&
      identical(_invitation, invite) &&
      invite.isLiveAt(_now);
  bool _busy = false, _fresh = false, _confirming = false;
  String _notice = '';

  String tr(String zh, String en) => widget.english ? en : zh;
  int get _now =>
      widget.nowMillis?.call() ?? DateTime.now().millisecondsSinceEpoch;
  bool get _current =>
      mounted &&
      widget.api.remoteAvailable &&
      (widget.isCurrent?.call() ?? true);
  bool get _canMutate =>
      _current && _fresh && !_busy && !_confirming && !_qrChecking;
  _InterfaceChoice? get _selection {
    for (final i in _interfaces) {
      if (i.id == _chosen) return i;
    }
    return null;
  }

  int? get _selectedPort {
    final n = int.tryParse(_port.text);
    return n != null && n >= 1024 && n <= 65535 ? n : null;
  }

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_refresh());
    });
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (!_current) {
        if (_fresh || _invitation != null || _status != null) {
          setState(_connectionChanged);
        }
      } else {
        // Rebuild the list when a record crosses its deadline, not every
        // second. The local timer cannot establish a phone's live connection.
        final now = _now;
        final previous = _deviceStatusTime;
        _deviceStatusTime = now;
        final deviceExpiryChanged =
            _fresh &&
            previous != null &&
            _devices.any(
              (row) =>
                  !row.revoked &&
                  (row.expiresAt <= now) != (row.expiresAt <= previous),
            );
        if (_invitation == null) {
          if (deviceExpiryChanged) setState(() {});
          return;
        }
        // Do not retain a credential beyond expiry or a moved clock.
        setState(() {
          if (!_invitation!.isLiveAt(_now)) {
            _invitation = null;
            _hideQr();
          } else if (_qrImage != null && !_qrVisibleContext) {
            _hideQr();
          }
        });
        // A listener may be closed or re-bound outside this dialog. While
        // the code is shown only, recheck the exact authenticated scope.
        if (_qrImage != null && ++_qrCheckTicks >= 5 && !_qrChecking) {
          _qrCheckTicks = 0;
          unawaited(_checkVisibleQr());
        }
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    if (!_qrVisibleContext) _hideQr();
  }

  @override
  void didUpdateWidget(covariant AxisRemoteDevicesDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.api, widget.api)) _connectionChanged();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    setState(() {
      _foreground = state == AppLifecycleState.resumed;
      // Re-enable the explicit Show action on resume, never reveal itself.
      if (!_foreground) _hideQr();
    });
  }

  // RawImage clones the render handle; this releases our single retained
  // handle, with no ImageProvider/global ImageCache entry or file output.
  void _hideQr() {
    _qrGeneration++;
    _qrCheckTicks = 0;
    _qrExpiry?.cancel();
    _qrExpiry = null;
    _qrImage?.dispose();
    _qrImage = null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    _hideQr();
    _invitation = null;
    _port.dispose();
    _portFocus.dispose();
    super.dispose();
  }

  void _connectionChanged() {
    _hideQr();
    _fresh = false;
    _status = null;
    _checkedAt = null;
    _invitation = null;
    _interfaces = const [];
    _devices = const [];
    _chosen = null;
    _notice = tr(
      '主机连接已变化，请重新连接主机后打开设备管理。',
      'Host connection changed. Reconnect the host and reopen device management.',
    );
  }

  void _guard() {
    if (!_current) throw const FormatException('remote connection changed');
  }

  List<_InterfaceChoice> _parseInterfaces(List<Json> values) {
    final seen = <String>{};
    return [
      for (final value in values)
        (() {
          final name = value['interfaceName'], address = value['address'];
          if (name is! String ||
              name.isEmpty ||
              name.length > 32 ||
              RegExp(r'[A-Za-z0-9_.:-]+').matchAsPrefix(name)?.end !=
                  name.length ||
              address is! String ||
              !seen.add('$name|$address')) {
            throw const FormatException('remote interface');
          }
          RemoteScope.fromJson({
            'endpoint': 'https://$address:1024',
            'tlsFingerprint': 'a' * 64,
            'runtimeId': 'a' * 64,
            'journalId': 'a' * 64,
          });
          return _InterfaceChoice(name, address);
        })(),
    ];
  }

  _DeviceRow _parseDevice(Json value) {
    final id = value['id'], name = value['name'], expires = value['expiresAt'];
    final created = value['createdAt'], revoked = value['revokedAt'];
    if (!isRemoteActorId(id) ||
        value['role'] != 'approver' ||
        name is! String ||
        name.trim().isEmpty ||
        name.length > 64 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(name) ||
        created is! int ||
        created <= 0 ||
        expires is! int ||
        expires - created != 86400000 ||
        expires > 8640000000000000 ||
        (revoked != null && (revoked is! int || revoked < created))) {
      throw const FormatException('remote device');
    }
    return _DeviceRow(id as String, name, created, expires, revoked != null);
  }

  List<_DeviceRow> _parseDevices(List<Json> values) {
    final seen = <String>{};
    return [
      for (final value in values)
        (() {
          final device = _parseDevice(value);
          if (!seen.add(device.id)) {
            throw const FormatException('remote device');
          }
          return device;
        })(),
    ];
  }

  void _applyStatus(_ListenerStatus status) {
    _status = status;
    _checkedAt = _now;
    _fresh = true;
    if (status.state != 'active' || _invitation?.scope != status.scope) {
      _hideQr();
      _invitation = null;
    }
  }

  Future<void> _run(
    Future<void> Function() action, {
    bool mutation = false,
  }) async {
    if (_busy || _confirming || _qrChecking) return;
    if (!_current) {
      if (mounted) setState(_connectionChanged);
      return;
    }
    if (mutation && !_fresh) return;
    setState(() {
      // Every explicit refresh/action hides a previously revealed code.
      _hideQr();
      _busy = true;
      _notice = '';
    });
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        if (!_current) {
          _connectionChanged();
        } else {
          _fresh = false;
          _invitation = null;
          final code = error is AxisApiError ? error.code : null;
          if (code == 'remote_unsupported') {
            _notice = tr(
              '当前主机版本不支持手机连接管理，请更新并重新连接本机主机。',
              'This host version does not support phone device management. Update and reconnect the local host.',
            );
          } else if (const [
            'remote_instance_changed',
            'remote_unverified',
          ].contains(code)) {
            _notice = tr(
              '主机身份已变化或无法核实，请先重新连接本机主机。',
              'Host identity changed or cannot be verified. Reconnect the local host first.',
            );
          } else {
            _notice = mutation
                ? tr(
                    '结果未确认，请刷新后再决定。未自动重试。',
                    'Outcome unconfirmed. Refresh before deciding; nothing retried.',
                  )
                : tr(
                    '暂时无法核实状态，请刷新。',
                    'Status could not be verified. Refresh to try again.',
                  );
          }
        }
      });
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (!_current) _connectionChanged();
        });
        final message = _notice;
        if (message.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _busy || _notice != message) return;
            final feedback = _feedback.currentContext;
            if (feedback != null) {
              unawaited(Scrollable.ensureVisible(feedback));
            }
          });
        }
      }
    }
  }

  Future<void> _refresh() => _run(() async {
    final status = _ListenerStatus.parse(await widget.api.remoteStatus());
    _guard();
    final devices = _parseDevices(await widget.api.remoteDevices());
    _guard();
    final interfaces = status.state == 'closed'
        ? _parseInterfaces(await widget.api.remoteInterfaces())
        : <_InterfaceChoice>[];
    _guard();
    setState(() {
      _applyStatus(status);
      _devices = devices;
      _deviceStatusTime = _now;
      _interfaces = interfaces;
      if (_selection == null) _chosen = null;
      if (_invitation != null && !_invitation!.isLiveAt(_now)) {
        _invitation = null;
      }
    });
  });

  Future<bool> _confirm(String title, String explanation, String label) async {
    if (!_canMutate) return false;
    setState(() {
      _hideQr();
      _confirming = true;
    });
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(explanation),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(tr('取消', 'Cancel')),
            ),
            FilledButton(
              key: const ValueKey('remote-confirm'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(label),
            ),
          ],
        ),
      );
      return confirmed == true && _current && _fresh;
    } finally {
      if (mounted) setState(() => _confirming = false);
    }
  }

  Future<void> _start() async {
    final selected = _selection, port = _selectedPort;
    if (!_canMutate ||
        _status?.state != 'closed' ||
        selected == null ||
        port == null) {
      return;
    }
    final ok = await _confirm(
      tr('开启手机连接？', 'Enable phone connection?'),
      tr(
        '只在你信任的同一私有网络开启。\n${selected.name} · ${selected.address}:$port\n关闭此窗口不会关闭手机连接，可随时手动停止。',
        'Enable only on a private network you trust.\n${selected.name} · ${selected.address}:$port\nClosing this dialog does not stop the listener.',
      ),
      tr('开启连接', 'Enable connection'),
    );
    if (!ok ||
        !_canMutate ||
        _selection?.id != selected.id ||
        _selectedPort != port) {
      return;
    }
    await _run(() async {
      final status = _ListenerStatus.parse(
        await widget.api.remoteStart(
          interfaceName: selected.name,
          address: selected.address,
          port: port,
          confirm: true,
        ),
      );
      _guard();
      setState(() {
        _applyStatus(status);
        _interfaces = const [];
        _chosen = null;
      });
    }, mutation: true);
  }

  Future<void> _stop() async {
    if (!_canMutate || !const ['active', 'starting'].contains(_status?.state)) {
      return;
    }
    final ok = await _confirm(
      tr('停止手机连接？', 'Stop phone connection?'),
      tr(
        '手机将断开连接，未使用的邀请失效。本机主机继续运行。已授权设备记录仍保留，可单独撤销。',
        'Phones disconnect and unused invites expire. The local host keeps running. Device enrollments remain until revoked.',
      ),
      tr('停止连接', 'Stop connection'),
    );
    if (!ok || !_canMutate) return;
    setState(() => _invitation = null);
    await _run(() async {
      final status = _ListenerStatus.parse(
        await widget.api.remoteStop(confirm: true),
      );
      _guard();
      final interfaces = status.state == 'closed'
          ? _parseInterfaces(await widget.api.remoteInterfaces())
          : <_InterfaceChoice>[];
      _guard();
      setState(() {
        _applyStatus(status);
        _interfaces = interfaces;
        _chosen = null;
      });
    }, mutation: true);
  }

  Future<void> _invite() async {
    final scope = _status?.scope;
    if (!_canMutate || scope == null) return;
    // Issuing a new code invalidates any previous code, even if the reply
    // is lost. Never keep copying the previous code after a new attempt.
    setState(() => _invitation = null);
    await _run(() async {
      final invitation = RemoteInvitation.fromJson(
        await widget.api.remoteInvite(confirm: true),
      );
      _guard();
      if (invitation.scope != scope ||
          !invitation.isLiveAt(_now) ||
          _status?.scope != scope) {
        throw const FormatException('remote invitation');
      }
      setState(() => _invitation = invitation);
    }, mutation: true);
  }

  Future<void> _copy() async {
    final invitation = _invitation;
    if (!_canMutate || invitation == null || !invitation.isLiveAt(_now)) return;
    // One final read-only host check before explicit user-initiated copying.
    // No automatic clipboard writes/clears and no raw credential rendering.
    await _run(() async {
      final status = _ListenerStatus.parse(await widget.api.remoteStatus());
      _guard();
      if (status.state != 'active' ||
          status.scope != invitation.scope ||
          _invitation != invitation ||
          !invitation.isLiveAt(_now)) {
        setState(() {
          _applyStatus(status);
          _invitation = null;
          _fresh = false;
          _notice = tr(
            '连接状态或邀请已变化，请刷新后再决定。',
            'Connection or invitation changed. Refresh before deciding.',
          );
        });
        return;
      }
      await Clipboard.setData(
        ClipboardData(text: jsonEncode(invitation.toJson())),
      );
      _guard();
      setState(() {
        _notice = tr(
          '已复制。只粘贴到你信任的手机 Axis，不要分享。',
          'Copied. Paste only into Axis on your trusted phone; do not share.',
        );
      });
    });
  }

  Future<ui.Image> _renderQr(String payload) async {
    final bytes = await _qrRenderer
        .invokeMethod<Uint8List>('render', payload)
        .timeout(const Duration(seconds: 3));
    // The bounded local native encoder returns a PNG with square integral
    // dimensions. Reject malformed or enormous data before image allocation.
    if (bytes == null ||
        bytes.length < 24 ||
        bytes.length > 1024 * 1024 ||
        const [
          137,
          80,
          78,
          71,
          13,
          10,
          26,
          10,
        ].asMap().entries.any((e) => bytes[e.key] != e.value)) {
      throw const FormatException('qr image');
    }
    final header = ByteData.sublistView(bytes);
    if (header.getUint32(8) != 13 || header.getUint32(12) != 0x49484452) {
      throw const FormatException('qr image');
    }
    final width = header.getUint32(16), height = header.getUint32(20);
    if (width != height || width < 64 || width > 1536) {
      throw const FormatException('qr image');
    }
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      if (codec.frameCount != 1) throw const FormatException('qr image');
      final frame = await codec.getNextFrame();
      return frame.image;
    } finally {
      codec.dispose();
    }
  }

  Future<void> _showQr() async {
    final invitation = _invitation;
    if (!_qrSupported ||
        !_canMutate ||
        !_qrVisibleContext ||
        invitation == null ||
        !invitation.isLiveAt(_now)) {
      return;
    }
    await _run(() async {
      final generation = _qrGeneration;
      final status = _ListenerStatus.parse(await widget.api.remoteStatus());
      _guard();
      if (status.state != 'active' ||
          status.scope != invitation.scope ||
          !identical(_invitation, invitation) ||
          !invitation.isLiveAt(_now)) {
        setState(() {
          _applyStatus(status);
          _invitation = null;
          _fresh = false;
          _notice = tr(
            '连接状态或邀请已变化，请刷新后再决定。',
            'Connection or invitation changed. Refresh before deciding.',
          );
        });
        return;
      }
      if (!_qrBindingCurrent(invitation, generation)) return;
      setState(() => _applyStatus(status));
      ui.Image? image;
      try {
        // Exactly the same complete JSON as the explicit clipboard fallback.
        // No text label, persistence, clipboard operation or logging.
        image = await _renderQr(jsonEncode(invitation.toJson()));
        if (!_qrBindingCurrent(invitation, generation)) return;
        setState(() {
          _qrImage = image;
          image = null;
          _qrCheckTicks = 0;
          _qrExpiry = Timer(
            Duration(milliseconds: invitation.expiresAt - _now),
            () {
              if (!mounted || _qrGeneration != generation) return;
              setState(() {
                _hideQr();
                if (!invitation.isLiveAt(_now)) _invitation = null;
              });
            },
          );
        });
      } catch (_) {
        // Rendering failure is not a host mutation or an invalid invitation.
        // Keep the independently verified copy fallback.
        if (_qrBindingCurrent(invitation, generation)) {
          setState(() {
            _notice = tr(
              '暂时无法显示二维码，仍可复制邀请。',
              'QR code unavailable. You can still copy the invitation.',
            );
          });
        }
      } finally {
        image?.dispose();
      }
    });
  }

  Future<void> _checkVisibleQr() async {
    final invite = _invitation, generation = _qrGeneration;
    if (_qrImage == null ||
        invite == null ||
        !_canMutate ||
        !_qrBindingCurrent(invite, generation)) {
      return;
    }
    setState(() => _qrChecking = true);
    try {
      final status = _ListenerStatus.parse(await widget.api.remoteStatus());
      if (!_qrBindingCurrent(invite, generation)) return;
      if (status.state != 'active' || status.scope != invite.scope) {
        setState(() {
          _hideQr();
          _applyStatus(status);
          _invitation = null;
          _fresh = false;
          _notice = tr(
            '连接状态或邀请已变化，请刷新后再决定。',
            'Connection or invitation changed. Refresh before deciding.',
          );
        });
      } else {
        setState(() => _applyStatus(status));
      }
    } catch (_) {
      if (_qrBindingCurrent(invite, generation)) {
        setState(() {
          _hideQr();
          _invitation = null;
          _fresh = false;
          _notice = tr(
            '暂时无法核实状态，请刷新。',
            'Status could not be verified. Refresh to try again.',
          );
        });
      }
    } finally {
      if (mounted) setState(() => _qrChecking = false);
    }
  }

  Future<void> _revoke(_DeviceRow device) async {
    if (!_canMutate || device.revoked) return;
    final ok = await _confirm(
      tr('撤销此授权？', 'Revoke this authorization?'),
      tr(
        '${device.name}\n记录：${device.id}\n授权于 ${_dateLabel(device.createdAt)}\n\n仅撤销这一条授权，使用该授权的设备将立即失去访问权限；其他记录不受影响。',
        '${device.name}\nRecord: ${device.id}\nIssued ${_dateLabel(device.createdAt)}\n\nOnly this authorization is revoked. A device using it loses access immediately; other records are unchanged.',
      ),
      tr('撤销授权', 'Revoke authorization'),
    );
    if (!ok || !_canMutate) return;
    setState(() => _invitation = null);
    await _run(() async {
      final result = _parseDevice(
        await widget.api.remoteRevoke(deviceId: device.id, confirm: true),
      );
      _guard();
      if (result.id != device.id || !result.revoked) {
        throw const FormatException('remote revoke');
      }
      setState(() {
        _devices = [
          for (final row in _devices)
            if (row.id == result.id) result else row,
        ];
      });
    }, mutation: true);
  }

  String _statusText() {
    if (_busy) return tr('等待主机确认', 'Waiting for host');
    if (!_fresh) {
      return tr('状态未核实', 'Status unverified');
    }
    return switch (_status?.state) {
      'closed' => tr('连接服务已关闭', 'Connection service off'),
      'active' => tr('连接服务已开启', 'Connection service on'),
      'starting' => tr('正在开启', 'Starting'),
      'stopping' => tr('正在停止', 'Stopping'),
      _ => tr('状态未核实', 'Status unverified'),
    };
  }

  String? _checkedLabel() {
    final millis = _checkedAt;
    if (millis == null || !_fresh) return null;
    final local = DateTime.fromMillisecondsSinceEpoch(millis);
    String pad(int n) => n.toString().padLeft(2, '0');
    final time = '${pad(local.hour)}:${pad(local.minute)}:${pad(local.second)}';
    return tr(
      '上次核实 $time · 状态可能变化，可刷新',
      'Last checked $time · Refresh for current state',
    );
  }

  String? _closedReason() => switch (_status?.reason) {
    'interface_or_identity_changed' => tr(
      '网络或主机身份已变化，监听已停止。',
      'Network or host identity changed; listener stopped.',
    ),
    'listener_error' || 'listener_closed' || 'start_failed' => tr(
      '上次连接未正常开启或已停止。',
      'The previous listener stopped or could not start.',
    ),
    _ => null,
  };

  Widget _small(String text) => Text(
    text,
    style: Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
  );

  Widget _section(String name) =>
      Text(name, style: Theme.of(context).textTheme.titleSmall);

  Widget _listener() {
    final colors = Theme.of(context).colorScheme;
    final status = _status;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              _fresh && status?.state == 'active' ? Icons.link : Icons.link_off,
              size: 20,
              color: _fresh && status?.state == 'active'
                  ? colors.primary
                  : colors.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _statusText(),
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            if (_busy)
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            const SizedBox(width: 8),
            TextButton.icon(
              key: const ValueKey('remote-refresh'),
              onPressed: _busy || _confirming || _qrChecking || !_current
                  ? null
                  : _refresh,
              icon: const Icon(Icons.refresh, size: 16),
              label: Text(tr('刷新', 'Refresh')),
            ),
          ],
        ),
        if (_busy)
          _small(
            tr(
              '请求处理中，请稍候。不会重复发送。',
              'Request in progress. Please wait; it will not be repeated.',
            ),
          )
        else if (_checkedLabel() case final checked?)
          _small(checked),
        if (_fresh && status?.state == 'closed') ...[
          if (_closedReason() case final reason?) _small(reason),
          if (_interfaces.isEmpty)
            _small(
              tr(
                '暂未发现可用的私有 IPv4 网络。连接可信局域网后刷新。',
                'No private IPv4 interface found. Connect to a trusted network and refresh.',
              ),
            )
          else ...[
            const SizedBox(height: 6),
            _small(
              tr(
                '选择手机所在的可信局域网（Mac 可用网线，手机可用 Wi-Fi）及端口。',
                'Choose the trusted local network your phone uses (Mac can use Ethernet, phone Wi-Fi), and a port.',
              ),
            ),
            const SizedBox(height: 8),
            InputDecorator(
              decoration: InputDecoration(
                labelText: tr('网络接口', 'Network interface'),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 5,
                ),
              ),
              child: DropdownButtonHideUnderline(
                child: DropdownButton<String>(
                  key: const ValueKey('remote-interface'),
                  value: _selection?.id,
                  isExpanded: true,
                  hint: Text(tr('选择网络', 'Choose network')),
                  onChanged: !_canMutate
                      ? null
                      : (value) => setState(() => _chosen = value),
                  items: [
                    for (final choice in _interfaces)
                      DropdownMenuItem(
                        value: choice.id,
                        child: Text(
                          choice.label,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            LayoutBuilder(
              builder: (context, box) {
                final portField = TextField(
                  key: const ValueKey('remote-port'),
                  controller: _port,
                  focusNode: _portFocus,
                  enabled: _canMutate,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(5),
                  ],
                  decoration: InputDecoration(
                    labelText: tr('端口（可改）', 'Port (editable)'),
                    hintText: '8799',
                    errorText: _port.text.isNotEmpty && _selectedPort == null
                        ? '1024–65535'
                        : null,
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() {}),
                );
                final startButton = FilledButton(
                  key: const ValueKey('remote-start'),
                  onPressed:
                      _canMutate && _selection != null && _selectedPort != null
                      ? _start
                      : null,
                  child: Text(tr('开启连接', 'Enable connection')),
                );
                final narrow =
                    box.maxWidth < 360 ||
                    MediaQuery.textScalerOf(context).scale(14) > 19;
                // A single stable Wrap keeps the same editable node parent
                // across width changes. Only geometry changes; do not move
                // the focused port controller between Row/Column subtrees.
                final actionWidth = narrow ? box.maxWidth : 174.0;
                final portWidth = narrow
                    ? box.maxWidth
                    : box.maxWidth - actionWidth - 12;
                return Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    SizedBox(width: portWidth, child: portField),
                    SizedBox(width: actionWidth, child: startButton),
                  ],
                );
              },
            ),
          ],
        ],
        if (_fresh &&
            const [
              'active',
              'starting',
              'stopping',
            ].contains(status?.state)) ...[
          const SizedBox(height: 5),
          Row(
            children: [
              Expanded(
                child: Text(
                  '${status!.address}:${status.port}',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
              OutlinedButton(
                key: const ValueKey('remote-stop'),
                onPressed: _canMutate && status.state != 'stopping'
                    ? _stop
                    : null,
                child: Text(tr('停止连接', 'Stop connection')),
              ),
            ],
          ),
          _small(
            tr(
              '仅限此可信局域网，不支持跨互联网连接。关闭窗口不停止服务；开启不等于手机在线。',
              'Trusted local network only; no Internet-wide connection. Closing this dialog leaves the service on; on does not mean a phone is online.',
            ),
          ),
        ],
      ],
    );
  }

  void _chooseJourney(bool newDevice) {
    if (_busy || _confirming || _qrChecking || _newDevice == newDevice) return;
    setState(() {
      // Leaving the invitation page hides it and invalidates any late image.
      // Navigation itself does not touch the host or create an invitation.
      _hideQr();
      _newDevice = newDevice;
    });
  }

  Widget _journeyTabs() => Row(
    children: [
      for (final entry in [
        (false, 'remote-choose-existing', tr('已有授权', 'Authorizations')),
        (true, 'remote-choose-new', tr('新增设备', 'Add device')),
      ]) ...[
        if (entry.$1) const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            selected: _newDevice == entry.$1,
            // Keep the same native-facing button semantics on selection.
            child: OutlinedButton(
              key: ValueKey(entry.$2),
              style: OutlinedButton.styleFrom(
                backgroundColor: _newDevice == entry.$1
                    ? Theme.of(context).colorScheme.secondaryContainer
                    : null,
                foregroundColor: _newDevice == entry.$1
                    ? Theme.of(context).colorScheme.onSecondaryContainer
                    : null,
                side: BorderSide(
                  color: _newDevice == entry.$1
                      ? Theme.of(context).colorScheme.secondaryContainer
                      : Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
              onPressed: _busy || _confirming || _qrChecking
                  ? null
                  : () => _chooseJourney(entry.$1),
              child: Text(
                entry.$3,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: _newDevice == entry.$1
                      ? FontWeight.w600
                      : FontWeight.normal,
                ),
              ),
            ),
          ),
        ),
      ],
    ],
  );

  Widget _newDeviceJourney() {
    if (_fresh && _status?.state == 'active') return _invites();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _section(tr('新增设备', 'Add a device')),
        const SizedBox(height: 6),
        _small(
          _fresh && _status?.state == 'closed'
              ? tr(
                  '请先在上方选择可信局域网并开启连接服务。开启后才可手动生成邀请。',
                  'Choose a trusted local network and enable the service above. Then you can explicitly generate an invite.',
                )
              : tr(
                  '连接服务必须已开启且主机状态已核实，才能生成邀请。请查看上方状态。',
                  'The connection service must be on and verified before generating an invitation. Check the status above.',
                ),
        ),
      ],
    );
  }

  Widget _invites() {
    final invitation = _invitation;
    final qr =
        _qrImage != null &&
            invitation != null &&
            _qrBindingCurrent(invitation, _qrGeneration)
        ? _qrImage
        : null;
    final seconds = invitation == null
        ? 0
        : ((invitation.expiresAt - _now + 999) ~/ 1000).clamp(0, 300);
    final countdown =
        '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _section(tr('配对邀请', 'Pairing invitation')),
        const SizedBox(height: 5),
        _small(
          tr(
            '在信任的手机 Axis 中选择首次配对。只为新增设备或确需重新授权生成邀请。',
            'Choose first pairing in Axis on your trusted phone. Generate an invite only for a new device or renewed authorization.',
          ),
        ),
        const SizedBox(height: 4),
        _small(
          tr(
            '一次性邀请，5 分钟内使用。生成新邀请会使旧邀请失效。',
            'Single-use invite, valid for 5 minutes. Generating a new invite invalidates the old one.',
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.tonal(
              key: const ValueKey('remote-invite'),
              onPressed: _canMutate && _status?.scope != null ? _invite : null,
              child: Text(
                invitation == null
                    ? tr('生成配对邀请', 'Generate invite')
                    : tr('生成新邀请', 'New invite'),
              ),
            ),
            if (invitation != null) ...[
              if (qr == null) ...[
                const Icon(Icons.lock_outline, size: 16),
                Text(
                  tr('已隐藏 · $countdown', 'Hidden · $countdown'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (_qrSupported)
                  OutlinedButton.icon(
                    key: const ValueKey('remote-show-qr'),
                    onPressed:
                        _canMutate &&
                            _qrVisibleContext &&
                            invitation.isLiveAt(_now)
                        ? _showQr
                        : null,
                    icon: const Icon(Icons.qr_code_2, size: 16),
                    label: Text(tr('显示二维码', 'Show QR')),
                  ),
              ],
              OutlinedButton.icon(
                key: const ValueKey('remote-copy'),
                onPressed: _canMutate && invitation.isLiveAt(_now)
                    ? _copy
                    : null,
                icon: const Icon(Icons.copy, size: 15),
                label: Text(tr('复制邀请', 'Copy invite')),
              ),
            ],
          ],
        ),
        if (invitation != null) ...[
          const SizedBox(height: 6),
          _small(
            qr == null
                ? tr(
                    '邀请默认隐藏。仅向你信任的手机 Axis 出示或粘贴；不要分享。',
                    'Hidden by default. Show or paste only into Axis on your trusted phone; do not share.',
                  )
                : tr(
                    '仅在你信任的 iPhone Axis 中选择扫码。请勿截图、录屏或分享此邀请码。',
                    'Choose Scan only in Axis on your trusted iPhone. Do not capture, record or share this invitation.',
                  ),
          ),
          if (qr != null) ...[
            const SizedBox(height: 12),
            Center(
              child: LayoutBuilder(
                builder: (context, box) => Semantics(
                  label: tr('一次性配对二维码', 'Single-use pairing QR code'),
                  image: true,
                  child: RawImage(
                    key: const ValueKey('remote-qr-image'),
                    image: qr,
                    width: box.maxWidth.clamp(0.0, 264.0),
                    height: box.maxWidth.clamp(0.0, 264.0),
                    fit: BoxFit.contain,
                    filterQuality: ui.FilterQuality.none,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            // Keep expiration and the immediate hide action next to the
            // image, even when the dialog scrolls at narrow window sizes.
            Center(
              child: Wrap(
                spacing: 12,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _small(tr('剩余 $countdown', 'Expires in $countdown')),
                  TextButton.icon(
                    key: const ValueKey('remote-hide-qr'),
                    onPressed: () => setState(_hideQr),
                    icon: const Icon(Icons.visibility_off_outlined, size: 16),
                    label: Text(tr('隐藏二维码', 'Hide QR')),
                  ),
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }

  String _dateLabel(int millis) {
    final local = DateTime.fromMillisecondsSinceEpoch(millis);
    String pad(int n) => n.toString().padLeft(2, '0');
    return '${local.year}-${pad(local.month)}-${pad(local.day)} '
        '${pad(local.hour)}:${pad(local.minute)}:${pad(local.second)}';
  }

  Widget _deviceRecord(_DeviceRow row, int now, int? collisionPosition) {
    final colors = Theme.of(context).colorScheme;
    final expired = row.expiresAt <= now;
    final status = row.revoked
        ? tr('已撤销', 'Revoked')
        : expired
        ? tr('已过期', 'Expired')
        : tr('未过期', 'Unexpired');
    // Do not expose the full record identifier in the list. Where suffixes
    // collide, preserve every row and display its position. Revocation's
    // explicit confirmation identifies the exact full record.
    final reference = collisionPosition == null
        ? '…${row.suffix}'
        : tr(
            '…${row.suffix} · 第 $collisionPosition 条',
            '…${row.suffix} · Row $collisionPosition',
          );
    return Padding(
      key: ValueKey('remote-record-${row.id}'),
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Icon(
              Icons.phone_iphone,
              size: 20,
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.name,
                  key: ValueKey('remote-record-name-${row.id}'),
                  softWrap: true,
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 10,
                  runSpacing: 3,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      status,
                      key: ValueKey('remote-record-status-${row.id}'),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: row.revoked || expired
                            ? colors.onSurfaceVariant
                            : colors.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    _small(tr('记录 $reference', 'Record $reference')),
                  ],
                ),
                _small(
                  tr(
                    '授权于 ${_dateLabel(row.createdAt)}',
                    'Issued ${_dateLabel(row.createdAt)}',
                  ),
                ),
                _small(
                  tr(
                    '到期于 ${_dateLabel(row.expiresAt)}',
                    'Expires ${_dateLabel(row.expiresAt)}',
                  ),
                ),
              ],
            ),
          ),
          if (!row.revoked)
            TextButton(
              key: ValueKey('remote-revoke-${row.id}'),
              onPressed: _canMutate ? () => _revoke(row) : null,
              style: TextButton.styleFrom(foregroundColor: colors.error),
              child: Text(tr('撤销', 'Revoke')),
            ),
        ],
      ),
    );
  }

  Widget _deviceList() {
    final now = _now;
    final revoked = _devices.where((row) => row.revoked).length;
    final expired = _devices
        .where((row) => !row.revoked && row.expiresAt <= now)
        .length;
    final unexpired = _devices.length - revoked - expired;
    final suffixCounts = <String, int>{};
    for (final row in _devices) {
      suffixCounts.update(row.suffix, (count) => count + 1, ifAbsent: () => 1);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _section(tr('手机授权记录', 'Phone authorization records')),
        const SizedBox(height: 5),
        _small(
          tr(
            '已配对的手机先使用原授权重连，不需要重新扫码。',
            'Already paired? Reconnect the original authorization without scanning again.',
          ),
        ),
        const SizedBox(height: 6),
        if (!_fresh)
          _small(tr('刷新后才可管理授权记录。', 'Refresh before managing authorizations.'))
        else if (_devices.isEmpty) ...[
          _small(tr('还没有远程授权记录。', 'No remote authorization records yet.')),
          TextButton.icon(
            key: const ValueKey('remote-empty-add-device'),
            onPressed: _busy || _confirming || _qrChecking
                ? null
                : () => _chooseJourney(true),
            icon: const Icon(Icons.add),
            label: Text(tr('新增设备', 'Add device')),
          ),
        ] else ...[
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              _small(
                tr(
                  '共 ${_devices.length} 条记录',
                  _devices.length == 1
                      ? '1 record'
                      : '${_devices.length} records',
                ),
              ),
              _small(tr('未过期 $unexpired', 'Unexpired $unexpired')),
              _small(tr('已过期 $expired', 'Expired $expired')),
              _small(tr('已撤销 $revoked', 'Revoked $revoked')),
            ],
          ),
          const SizedBox(height: 4),
          _small(
            tr(
              '记录数不等于手机数量。同名记录不一定来自同一部手机；未过期不代表在线。',
              'Record count is not phone count. Matching names do not establish device identity; unexpired does not mean online.',
            ),
          ),
          if (suffixCounts.values.any((count) => count > 1))
            _small(
              tr(
                '有记录尾号相同；请在撤销确认中核对完整记录标识。',
                'Some record suffixes match; check the full identifier in the revoke confirmation.',
              ),
            ),
          const SizedBox(height: 4),
          for (var i = 0; i < _devices.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            _deviceRecord(
              _devices[i],
              now,
              suffixCounts[_devices[i].suffix]! > 1 ? i + 1 : null,
            ),
          ],
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final available =
        (size.height - MediaQuery.viewInsetsOf(context).bottom - 36)
            .clamp(120.0, 640.0)
            .toDouble();
    // Ordinary modal dismissal is guarded during a bounded in-flight
    // action. The native app lifecycle (including Command-Q) is untouched.
    return PopScope(
      canPop: !_busy && !_confirming,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && mounted) setState(_hideQr);
      },
      child: Dialog(
        key: const ValueKey('remote-devices-dialog'),
        insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 640, maxHeight: available),
          child: SizedBox(
            width: 640,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          tr('手机连接', 'Phone connection'),
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      FilledButton.tonal(
                        key: const ValueKey('remote-done'),
                        onPressed: _busy || _confirming
                            ? null
                            : () {
                                setState(_hideQr);
                                Navigator.of(context).pop();
                              },
                        child: Text(tr('完成', 'Done')),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _listener(),
                          if (_notice.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Semantics(
                              key: _feedback,
                              liveRegion: true,
                              child: _small(_notice),
                            ),
                          ],
                          const SizedBox(height: 12),
                          const Divider(height: 1),
                          const SizedBox(height: 12),
                          _journeyTabs(),
                          const SizedBox(height: 14),
                          if (_newDevice)
                            _newDeviceJourney()
                          else
                            _deviceList(),
                        ],
                      ),
                    ),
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
