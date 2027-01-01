// Explicitly injected managed-QA connection screen. Ordinary AxisApi and
// production device settings cannot enter this branch. All reads/mutations
// use freshly proved local admin control and never fall back to V1.
import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'axis_api.dart';
import 'remote_admin_v2.dart';
import 'remote_invitation_v2.dart';

class RemoteRenewalFixtureDialog extends StatefulWidget {
  const RemoteRenewalFixtureDialog({
    super.key,
    required this.api,
    required this.english,
    this.isCurrent,
    this.nowMillis,
  });
  final AxisApi api;
  final bool english;
  final bool Function()? isCurrent;
  final int Function()? nowMillis;
  @override
  State<RemoteRenewalFixtureDialog> createState() => _DialogState();
}

class _DialogState extends State<RemoteRenewalFixtureDialog>
    with WidgetsBindingObserver {
  bool _foreground = true;
  int _epoch = 0;
  RemoteRenewalFixtureStatus? _status;
  List<RemoteRenewalDevice> _devices = [];
  RemoteInvitationV2? _invite;
  Timer? _expiry;
  final _port = TextEditingController(text: '8799');
  bool _busy = false,
      _conf = false,
      _shown = false,
      _enrollmentReady = false,
      _renewalReady = false;
  String _notice = '';
  bool get _current =>
      mounted &&
      _foreground &&
      widget.api.renewalFixtureEnabled &&
      (widget.isCurrent?.call() ?? true);
  bool get _can => _current && !_busy && !_conf && _status != null;
  int get _now =>
      widget.nowMillis?.call() ?? DateTime.now().millisecondsSinceEpoch;
  String tr(String zh, String en) => widget.english ? en : zh;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _expiry?.cancel();
    _port.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (active == _foreground) return;
    setState(() {
      _foreground = active;
      _epoch++;
      _status = null;
      _devices = [];
      _hide();
      _enrollmentReady = false;
      _renewalReady = false;
    });
  }

  void _hide() {
    _expiry?.cancel();
    _invite = null;
    _shown = false;
  }

  Future<T> _call<T>(RemoteAdminV2Consent c) =>
      widget.api.remoteRenewalFixture<T>(c);
  Future<void> _read() async {
    final epoch = _epoch;
    final state = await _call<RemoteRenewalFixtureStatus>(
      RemoteAdminV2Consent.renewalStatus(),
    );
    if (!_current || epoch != _epoch) return;
    final rows = state.scope == null
        ? <RemoteRenewalDevice>[]
        : await _call<List<RemoteRenewalDevice>>(
            RemoteAdminV2Consent.renewalDevices(state.scope!),
          );
    if (!_current || epoch != _epoch) return;
    setState(() {
      _status = state;
      _devices = rows;
    });
  }

  Future<void> _refresh() async {
    if (!_current || _busy || _conf) return;
    setState(() {
      _busy = true;
      _status = null;
      _devices = [];
      _hide();
      _notice = '';
    });
    try {
      await _read();
    } catch (_) {
      if (_current) {
        setState(
          () => _notice = tr(
            '无法核验当前授权。请刷新，不会自动切换到旧版。',
            'Unable to verify authorization. Refresh; no legacy fallback.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _action(
    String title,
    String detail,
    Future<void> Function() action, {
    bool keepInvite = false,
  }) async {
    if (!_can) return;
    final epoch = _epoch;
    setState(() {
      _conf = true;
      _hide();
    });
    final approved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(detail)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(tr('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(tr('确认', 'Confirm')),
          ),
        ],
      ),
    );
    if (!mounted) return;
    setState(() => _conf = false);
    if (approved != true || !_can || epoch != _epoch) return;
    setState(() {
      _busy = true;
      _notice = '';
    });
    try {
      await action();
      if (!_current || epoch != _epoch) {
        if (mounted) {
          setState(() {
            _hide();
            _status = null;
            _devices = [];
            _enrollmentReady = false;
            _renewalReady = false;
          });
        }
        return;
      }
      if (!keepInvite) await _read();
    } catch (_) {
      if (_current) {
        setState(() {
          _status = null;
          _devices = [];
          _hide();
          _enrollmentReady = false;
          _renewalReady = false;
          _notice = tr(
            '操作结果未获核验。请刷新状态后再决定，不会自动重试。',
            'Outcome not verified. Refresh before deciding; no automatic retry.',
          );
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _grantLabel(String state) => switch (state) {
    'active' => tr('续期已授权', 'Renewal granted'),
    'disabled' => tr('续期已停用', 'Renewal disabled'),
    'expired' => tr('续期授权已到期', 'Renewal grant expired'),
    'superseded' => tr('凭据已换代', 'Credential superseded'),
    _ => tr('未授权续期', 'Renewal not granted'),
  };
  String _date(int epoch) {
    try {
      return DateTime.fromMillisecondsSinceEpoch(epoch)
          .toLocal()
          .toString()
          .split('.')
          .first;
    } catch (_) {
      return tr('时间未知', 'Time unavailable');
    }
  }

  Future<void> _grant(RemoteRenewalDevice device, bool disable) async {
    final scope = _status?.scope;
    if (scope == null || !_can) return;
    final until = _now + 30 * 86400000;
    await _action(
      disable
          ? tr('停用此设备续期', 'Disable renewal')
          : tr('允许此设备续期 30 天', 'Grant renewal for 30 days'),
      '${device.name}\n${device.actor}\n${tr('设备密钥指纹', 'Installation fingerprint')}: ${device.fingerprint}\n${tr('主机地址', 'Host')}: ${scope.endpoint}\n${tr('证书指纹', 'Certificate pin')}: ${scope.tlsFingerprint}\n${tr('主机身份', 'Runtime identity')}: ${scope.runtimeId}\n${tr('记录身份', 'Journal identity')}: ${scope.journalId}\n${disable ? tr('当前短期授权仍有效；以后不能自动续期。', 'Current short credential remains valid; future renewal is disabled.') : '${tr('允许已绑定设备使用原设备密钥安全续期，至', 'Allow the bound device to renew by its original key until')} ${_date(until)}'}',
      () async {
        await _call<RemoteRenewalGrant>(
          RemoteAdminV2Consent.renewalGrant(
            actor: device.actor,
            fingerprint: device.fingerprint,
            scope: scope,
            expiresAt: disable ? null : until,
            epoch: disable ? device.grantEpoch : null,
            confirmed: true,
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    final scope = status?.scope;
    final active = scope != null;
    final ready = _can;
    return AlertDialog(
      key: const ValueKey('renewal-fixture-dialog'),
      title: Text(tr('设备续期 · 隔离验收', 'Device renewal · isolated QA')),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                tr(
                  '此入口仅供本机隔离验收，未启用正式手机连接。',
                  'Isolated local QA only; production phone connection is not enabled.',
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      status == null
                          ? tr('未核验', 'Unverified')
                          : active
                          ? tr('已核验本地主机', 'Verified local host')
                          : tr('连接已关闭', 'Listener closed'),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('renewal-refresh'),
                    onPressed: _busy || _conf ? null : _refresh,
                    child: Text(tr('刷新', 'Refresh')),
                  ),
                ],
              ),
              if (_busy) const LinearProgressIndicator(),
              if (_notice.isNotEmpty)
                Semantics(liveRegion: true, child: Text(_notice)),
              if (status != null && !active) ...[
                OutlinedButton(
                  key: const ValueKey('renewal-prepare-enrollment'),
                  onPressed: ready
                      ? () => _action(
                          tr('准备设备身份结构', 'Prepare device identity'),
                          tr(
                            '备份隔离数据库，然后准备 V2 设备身份。',
                            'Back up isolated database and prepare V2 device identity.',
                          ),
                          () async {
                            await _call<RemoteAdminV2Prepared>(
                              RemoteAdminV2Consent.prepareRenewalEnrollment(
                                confirmed: true,
                              ),
                            );
                            if (_current) {
                              setState(() => _enrollmentReady = true);
                            }
                          },
                        )
                      : null,
                  child: Text(tr('准备设备身份', 'Prepare identity')),
                ),
                OutlinedButton(
                  key: const ValueKey('renewal-prepare'),
                  onPressed: ready && _enrollmentReady
                      ? () => _action(
                          tr('准备续期结构', 'Prepare renewal'),
                          tr(
                            '备份隔离数据库，允许后续使用可撤销续期授权。',
                            'Back up isolated database and prepare revocable renewal.',
                          ),
                          () async {
                            await _call<RemoteAdminV2Prepared>(
                              RemoteAdminV2Consent.prepareRenewal(
                                confirmed: true,
                              ),
                            );
                            if (_current) setState(() => _renewalReady = true);
                          },
                        )
                      : null,
                  child: Text(tr('准备续期', 'Prepare renewal')),
                ),
                TextField(
                  controller: _port,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: tr('本机端口', 'Local port'),
                  ),
                ),
                FilledButton(
                  key: const ValueKey('renewal-start'),
                  onPressed: ready && _renewalReady
                      ? () {
                          final p = int.tryParse(_port.text);
                          if (p == null || p < 1024 || p > 65535) return;
                          unawaited(
                            _action(
                              tr('开启隔离连接', 'Start isolated listener'),
                              '127.0.0.1:$p',
                              () async {
                                await _call<RemoteRenewalFixtureStatus>(
                                  RemoteAdminV2Consent.startRenewal(
                                    confirmed: true,
                                    interfaceName: 'lo0',
                                    port: p,
                                  ),
                                );
                              },
                            ),
                          );
                        }
                      : null,
                  child: Text(tr('开启连接', 'Start listener')),
                ),
              ],
              if (active) ...[
                Text(scope.endpoint),
                OutlinedButton(
                  key: const ValueKey('renewal-stop'),
                  onPressed: ready
                      ? () => _action(
                          tr('关闭连接', 'Stop listener'),
                          scope.endpoint,
                          () async {
                            await _call<RemoteRenewalFixtureStatus>(
                              RemoteAdminV2Consent.stopRenewal(confirmed: true),
                            );
                          },
                        )
                      : null,
                  child: Text(tr('关闭连接', 'Stop listener')),
                ),
                const Divider(),
                if (_devices.isEmpty) ...[
                  Text(
                    tr(
                      '尚无已绑定设备。仅初次绑定需创建一次性邀请。',
                      'No bound device. A one-time invitation is required only for initial binding.',
                    ),
                  ),
                  FilledButton(
                    key: const ValueKey('renewal-invite'),
                    onPressed: ready && _invite == null
                        ? () => _action(
                            tr('创建一次性邀请', 'Create one-time invite'),
                            tr(
                              '邀请仅用于隔离验收，并会替换尚未使用的邀请。',
                              'For isolated QA only; replaces any unused invitation.',
                            ),
                            () async {
                              final inv = await _call<RemoteInvitationV2>(
                                RemoteAdminV2Consent.inviteRenewal(
                                  confirmed: true,
                                  scope: scope,
                                ),
                              );
                              if (!_current) return;
                              setState(() => _invite = inv);
                              _expiry = Timer(
                                Duration(
                                  milliseconds: (inv.expiresAt - _now).clamp(
                                    0,
                                    60000,
                                  ),
                                ),
                                () {
                                  if (mounted) setState(_hide);
                                },
                              );
                            },
                            keepInvite: true,
                          )
                        : null,
                    child: Text(tr('创建首次绑定邀请', 'Create initial invitation')),
                  ),
                  if (_invite != null && _invite!.isLiveAt(_now)) ...[
                    OutlinedButton(
                      onPressed: ready
                          ? () => setState(() => _shown = true)
                          : null,
                      child: Text(tr('显示隔离邀请', 'Reveal QA invitation')),
                    ),
                    if (_shown) SelectableText(jsonEncode(_invite!.toJson())),
                  ],
                ],
                for (final d in _devices) ...[
                  Text(d.name, style: Theme.of(context).textTheme.titleMedium),
                  Text('${tr('设备身份', 'Device identity')} ${d.actor}'),
                  Text(
                    '${tr('凭据代次', 'Credential generation')} ${d.generation} · ${tr('短期授权到期', 'Short credential expires')} ${_date(d.expiresAt)}',
                  ),
                  Text(
                    '${_grantLabel(d.grantState)}${d.grantExpiresAt == null ? '' : ' · ${_date(d.grantExpiresAt!)}'}',
                  ),
                  if (d.grantState != 'active')
                    FilledButton(
                      key: ValueKey('renewal-grant-${d.actor}'),
                      onPressed: ready ? () => _grant(d, false) : null,
                      child: Text(tr('允许续期', 'Allow renewal')),
                    ),
                  if (d.grantEpoch != null && d.grantState != 'disabled')
                    OutlinedButton(
                      key: ValueKey('renewal-disable-${d.actor}'),
                      onPressed: ready ? () => _grant(d, true) : null,
                      child: Text(tr('停用续期', 'Disable renewal')),
                    ),
                  const Divider(),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy || _conf ? null : () => Navigator.pop(context),
          child: Text(tr('完成', 'Done')),
        ),
      ],
    );
  }
}
