// iPhone remote UI. All writes pass the durable remote session gate.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'remote_approval_presentation.dart';
import 'axis_api.dart' show Json, newDecisionId, AxisHistoryPage, AxisApiError;
import 'mutation_recovery.dart';
import 'native_remote_wire.dart';
import 'remote_credentials.dart';
import 'remote_device_binding_page.dart';
import 'remote_outbox.dart';
import 'remote_session.dart';
import 'workbench.dart';

typedef RemoteSessionFactory = RemoteSession Function(RemoteScope);
RemoteSession _nativeSession(RemoteScope scope) =>
    RemoteSession(scope: scope, wire: const NativeRemoteWire());

RemoteInvitation parseRemoteInvitation(String text, {required int now}) {
  try {
    if (text.isEmpty || utf8.encode(text).length > 2048) {
      throw FormatException();
    }
    final raw = jsonDecode(text);
    if (raw is! Json || jsonEncode(raw) != text) throw FormatException();
    final invitation = RemoteInvitation.fromJson(raw);
    if (!invitation.isLiveAt(now)) throw FormatException();
    return invitation;
  } catch (_) {
    throw const FormatException('Invalid or expired invitation');
  }
}

// Exactly one explicit credential read. Session itself re-verifies scope/time/actor.
final class _LoadedRecord implements RemoteCredentialsStore {
  const _LoadedRecord(this.record);
  final RemoteCredentialRecord record;
  @override
  Future<RemoteCredentialRecord?> load() async => record;
  @override
  Future<void> save(RemoteCredentialRecord record) async =>
      throw const RemoteCredentialException('invalid_input');
  @override
  Future<void> forget({required bool confirm}) async =>
      throw const RemoteCredentialException('invalid_input');
}

class RemoteAxisHome extends StatefulWidget {
  const RemoteAxisHome({
    super.key,
    required this.english,
    this.onPreferences,
    this.sessionFactory = _nativeSession,
    this.credentialStore,
    this.bindingNative = const NativeRemoteBinding(),
    this.outboxStore,
    this.pollInterval = const Duration(seconds: 3),
    this.now,
  });
  final bool english;
  final VoidCallback? onPreferences;
  final RemoteSessionFactory sessionFactory;
  final RemoteCredentialsStore? credentialStore;
  final RemoteBindingNative bindingNative;
  final RemoteOutboxStore? outboxStore;
  final Duration pollInterval;
  final int Function()? now;
  @override
  State<RemoteAxisHome> createState() => _RemoteAxisHomeState();
}

class _RemoteAxisHomeState extends State<RemoteAxisHome>
    with WidgetsBindingObserver {
  final _invite = TextEditingController();
  final _connectionScroll = ScrollController();
  static const _qrChannel = MethodChannel('axis/remote-qr-scan');
  static const _modelChannel = MethodChannel('axis/remote-credentials');
  bool _scanning = false, _scanned = false;
  String _scanNotice = '';
  int _scanGeneration = 0;
  Timer? _scanExpiry;
  final _name = TextEditingController(text: 'iPhone');
  bool _nameEdited = false, _restoreFeedback = false;
  bool _newDevice = false, _manualInvitation = false;
  bool _bindingAvailable = false;
  late final RemoteCredentialsStore _credentials =
      widget.credentialStore ?? NativeRemoteCredentials(now: _clock);
  late final RemoteOutboxStore _outbox =
      widget.outboxStore ?? const NativeRemoteOutboxStore();
  RemoteSession? _session;
  RemoteDurableSession? _durable;
  // In-memory only, for explicit foreground reconnect after a lost connection.
  // Explicit disconnect, lock, or app departure clears it.
  RemoteCredentialRecord? _temporary;
  Timer? _temporaryExpiry;
  RemoteSession? _restoringTemporarySession;
  Timer? _timer;
  // Routine polling is a read flight, not a user-visible busy transition.
  // Explicit operations reserve the foreground slot, then await this flight
  // and revalidate their own intent against the newly accepted state.
  Future<void>? _pollFlight;
  Json? _snapshot;
  List<RemoteOutboxEntry> _pending = const [];
  final _notRecorded = <String>{};
  bool _inFlight = false,
      _closing = false,
      _fresh = false,
      _storageReady = false;
  bool _remember = false, _showRecovery = false, _foreground = true;
  final _uncertainMessageKeys = <String>{};
  bool _modal = false;
  BuildContext? _modalContext;
  int _epoch = 0, _workbenchGeneration = 0, _foregroundGeneration = 0;
  String _notice = '';
  bool _informational = false;
  String tr(String zh, String en) => widget.english ? en : zh;
  int _clock() => widget.now?.call() ?? DateTime.now().millisecondsSinceEpoch;
  bool get _busy => _inFlight || _closing || _scanning || !_foreground;
  bool get _connected => _snapshot != null && _session?.isClosed == false;
  bool get _writeReady =>
      _foreground && _connected && _fresh && _storageReady && _pending.isEmpty;
  bool get _recoverReady =>
      _foreground &&
      _connected &&
      _fresh &&
      _storageReady &&
      _pending.isNotEmpty;
  bool get _canWrite => !_busy && _writeReady;
  bool get _canRecover => !_busy && _recoverReady;
  String? get _selected =>
      _snapshot?['workbench']['selectedSessionId'] as String?;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadModelLabel());
    unawaited(_loadBindingAvailability());
    if (widget.pollInterval > Duration.zero) {
      _timer = Timer.periodic(widget.pollInterval, (_) => _startPoll());
    }
  }

  Future<void> _loadBindingAvailability() async {
    try {
      final enabled = await widget.bindingNative.available();
      if (mounted) setState(() => _bindingAvailable = enabled);
    } catch (_) {
      /* no profile/feature: keep existing V1 journey */
    }
  }

  Future<void> _openDeviceBinding() async {
    if (!_bindingAvailable || _busy || _connected) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => RemoteDeviceBindingPage(
          english: widget.english,
          native: widget.bindingNative,
          initialName: _name.text,
          now: _clock,
        ),
      ),
    );
  }

  Future<void> _loadModelLabel() async {
    try {
      // Only a presentation label; no credential load, unique device ID,
      // user-assigned device name, or new connection is requested.
      final label = await _modelChannel.invokeMethod<String>('modelLabel');
      if (!mounted ||
          _nameEdited ||
          _busy ||
          _connected ||
          label == null ||
          label.length > 64 ||
          !RegExp(r'^(?:iPhone|iPad)(?: [A-Za-z0-9 ()-]+)?$').hasMatch(label)) {
        return;
      }
      setState(() => _name.text = label);
    } catch (_) {
      // Unknown/unavailable model: keep the editable generic label.
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state == AppLifecycleState.resumed) {
      setState(() => _foreground = true);
      final record = _temporary;
      if (record != null && !record.isLiveAt(_clock())) {
        _expireTemporary(record);
      }
      return; // no automatic connection or credential load
    }
    _foregroundGeneration++;
    setState(() => _foreground = false);
    // Inactive includes iOS local-network permission alerts. Suspend new
    // requests/polling but do not invalidate an in-flight explicit pair.
    if (state == AppLifecycleState.inactive) return;
    _invite.clear();
    _clearTemporary();
    final dialog = _modalContext;
    if (dialog != null &&
        dialog.mounted &&
        ModalRoute.of(dialog)?.isCurrent == true) {
      Navigator.of(dialog).pop();
    }
    if (!_closing) {
      unawaited(
        _disconnect(
          notice: tr(
            '为保护授权，离开应用后已断开。请手动连接。',
            'Disconnected when leaving the app. Reconnect explicitly.',
          ),
        ),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _cancelScan();
    _epoch++;
    _clearTemporary();
    unawaited(_session?.close() ?? Future<void>.value());
    _connectionScroll.dispose();
    _invite.dispose();
    _name.dispose();
    super.dispose();
  }

  bool _current(int epoch, [RemoteSession? session]) =>
      mounted &&
      epoch == _epoch &&
      (session == null || identical(session, _session));
  void _revealConnectionFeedback() {
    final message = _notice, epoch = _epoch;
    if (message.isEmpty || _connected) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_current(epoch) ||
          _connected ||
          _notice != message ||
          !_connectionScroll.hasClients) {
        return;
      }
      // The actual action has ended or failed. Bring its explanation back
      // into view; scrolling does not dispatch any request.
      _connectionScroll.jumpTo(0);
    });
  }

  void _say(String text, {bool informational = false}) {
    if (!mounted) return;
    setState(() {
      _notice = text;
      _informational = informational;
    });
    _revealConnectionFeedback();
  }

  void _startPoll() {
    if (!mounted || _busy || _modal || !_connected || _pollFlight != null) {
      return;
    }
    final epoch = _epoch;
    final flight = _pollState(epoch);
    _pollFlight = flight;
    unawaited(
      flight.whenComplete(() {
        if (identical(_pollFlight, flight)) _pollFlight = null;
      }),
    );
  }

  Future<void> _pollState(int epoch) async {
    try {
      await _sync(epoch, passive: true);
    } catch (_) {
      if (_current(epoch)) await _failed(epoch);
    }
  }

  Future<T?> _serial<T>(
    Future<T> Function(int) operation, {
    bool historyRead = false,
  }) async {
    if (_busy || !mounted) return null;
    final epoch = _epoch,
        poll = _pollFlight,
        foregroundGeneration = _foregroundGeneration;
    setState(() => _inFlight = true);
    try {
      if (poll != null) {
        await poll;
        // Reserve before waiting so no later timer/operation overtakes the
        // user. An app departure or superseded connection cancels this intent.
        if (!_current(epoch) ||
            !_foreground ||
            foregroundGeneration != _foregroundGeneration) {
          return null;
        }
      }
      return await operation(epoch);
    } catch (error) {
      if (historyRead && error is AxisApiError) {
        // Normal read-only failures do not invalidate the state or original
        // outbox. Auth failure closes the session and needs explicit reconnect.
        if (_current(epoch) && _session?.isClosed == true) await _failed(epoch);
        rethrow;
      }
      if (_current(epoch)) await _failed(epoch);
      if (historyRead) rethrow;
      return null;
    } finally {
      if (mounted) setState(() => _inFlight = false);
    }
  }

  Future<void> _failed(int epoch, {String? message}) async {
    if (!_current(epoch)) return;
    final detach = _session?.isClosed == true || _snapshot == null;
    final old = detach ? _session : null;
    setState(() {
      _fresh = false;
      _storageReady = false;
      _notRecorded.clear();
      _notice =
          message ??
          tr(
            '无法确认主机状态。请刷新或重新连接；原请求不会自动重试。',
            'Host state unconfirmed. Refresh or reconnect; no automatic retry.',
          );
      _informational = false;
      if (detach) {
        if (_temporary?.isLiveAt(_clock()) == true) _newDevice = false;
        _session = null;
        _durable = null;
        _snapshot = null;
        _pending = const [];
        _showRecovery = false;
      }
    });
    _revealConnectionFeedback();
    await old?.close();
  }

  Future<void> _disconnect({String? notice}) async {
    if (_closing) return;
    _cancelScan();
    final old = _session;
    final epoch = ++_epoch;
    _clearTemporary();
    _uncertainMessageKeys.clear();
    if (!mounted) {
      await old?.close();
      return;
    }
    setState(() {
      _closing = true;
      _session = null;
      _durable = null;
      _snapshot = null;
      _pending = const [];
      _notRecorded.clear();
      _fresh = false;
      _storageReady = false;
      _showRecovery = false;
      _remember = false;
      _newDevice = false;
      _manualInvitation = false;
      _restoreFeedback = false;
      _notice =
          notice ??
          tr('已断开。未确认记录保留。', 'Disconnected. Unconfirmed records retained.');
      _informational = true;
    });
    _invite.clear();
    try {
      await old?.close();
    } finally {
      if (_current(epoch)) setState(() => _closing = false);
    }
  }

  void _clearTemporary() {
    _temporaryExpiry?.cancel();
    _temporaryExpiry = null;
    _temporary = null;
    _restoringTemporarySession = null;
  }

  void _rememberTemporary(RemoteCredentialRecord record) {
    _clearTemporary();
    // Callers require the current epoch; successful explicit verification may
    // finish during iOS's inactive permission alert, not during background.
    // The transient-failure caller additionally requires foreground itself.
    if (!record.isLiveAt(_clock())) return;
    _temporary = record;
    _scheduleTemporaryExpiry(record);
  }

  void _scheduleTemporaryExpiry(RemoteCredentialRecord record) {
    // One timer is bound to the exact in-memory record, never to a saved
    // credential or a newly selected actor. No network or Keychain operation.
    if (!identical(record, _temporary)) return;
    final now = _clock();
    if (!record.isLiveAt(now)) {
      _expireTemporary(record);
      return;
    }
    _temporaryExpiry = Timer(
      Duration(milliseconds: record.expiresAt - now),
      () {
        if (!mounted || !identical(record, _temporary)) return;
        _scheduleTemporaryExpiry(record);
      },
    );
  }

  void _expireTemporary(RemoteCredentialRecord record) {
    if (!mounted || !identical(record, _temporary)) return;
    final session = _session;
    final ownsSession =
        session != null &&
        (identical(session, _restoringTemporarySession) ||
            (session.scope == record.scope &&
                session.actorId == record.actorId));
    _clearTemporary();
    final notice = _savedLoadFailure(
      const RemoteCredentialException('expired'),
    );
    if (ownsSession) {
      // Invalidates the epoch before closing, so a late read cannot publish
      // an expired actor or recreate the receipt.
      unawaited(_disconnect(notice: notice));
    } else {
      _say(notice);
    }
  }

  void _install(RemoteSession session) {
    _session = session;
    _durable = RemoteDurableSession(
      session: session,
      store: _outbox,
      now: _clock,
    );
  }

  // Never read the camera, pasteboard, or network automatically. The native
  // channel presents a camera only for this explicit action. Its result is
  // merely a candidate invitation; pairing remains a separate user action.
  Future<void> _cancelNativeScan() async {
    try {
      await _qrChannel
          .invokeMethod<void>('cancel')
          .timeout(const Duration(seconds: 2));
    } catch (_) {
      // Native also stops on scene background/engine disposal/timeout.
    }
  }

  void _forgetScanned() {
    _scanNotice = '';
    _scanExpiry?.cancel();
    _scanExpiry = null;
    _scanned = false;
  }

  void _cancelScan() {
    _scanGeneration++;
    if (_scanning) {
      _scanning = false;
      unawaited(_cancelNativeScan());
    }
    _forgetScanned();
  }

  String? get _candidateEndpoint {
    if (_invite.text.isEmpty) return null;
    try {
      return parseRemoteInvitation(_invite.text, now: _clock()).scope.endpoint;
    } catch (_) {
      return null;
    }
  }

  void _sayScanError(String message) {
    if (!mounted) return;
    setState(() => _scanNotice = message);
  }

  // The invite stays only in the existing obscured, in-memory field. This is
  // used after an explicit scan or a definitely pre-POST network failure.
  void _stageInvitation(RemoteInvitation invitation, int generation) {
    _invite.text = jsonEncode(invitation.toJson());
    setState(() => _scanned = true);
    _scanExpiry?.cancel();
    _scanExpiry = Timer(
      Duration(milliseconds: invitation.expiresAt - _clock()),
      () {
        if (!mounted || !_scanned || generation != _scanGeneration) return;
        _forgetScanned();
        _invite.clear();
        _sayScanError(
          tr(
            '邀请已过期，请在 Mac 生成新的邀请。',
            'Invitation expired. Generate a new one on Mac.',
          ),
        );
      },
    );
  }

  Future<void> _scanInvite() async {
    if (_busy || _connected || !mounted) return;
    final generation = ++_scanGeneration, epoch = _epoch;
    bool current() =>
        mounted &&
        generation == _scanGeneration &&
        epoch == _epoch &&
        _scanning;
    FocusManager.instance.primaryFocus?.unfocus();
    _invite.clear();
    setState(() {
      _scanning = true;
      _restoreFeedback = false;
      _forgetScanned();
      _notice = '';
    });
    try {
      final text = await _qrChannel
          .invokeMethod<String>('scan', {'english': widget.english})
          .timeout(const Duration(seconds: 95));
      if (!current() || text == null) return;
      final invitation = parseRemoteInvitation(text, now: _clock());
      // Reuse the same exact parser/format as pasted invitations. Store only
      // in the existing obscured controller, never in a notice or log.
      _stageInvitation(invitation, generation);
    } on TimeoutException {
      if (current()) {
        await _cancelNativeScan();
        if (current()) {
          _sayScanError(
            tr(
              '扫码超时，请重试或粘贴邀请。',
              'Scan timed out. Try again or paste the invitation.',
            ),
          );
        }
      }
    } on PlatformException catch (error) {
      if (current()) {
        _sayScanError(switch (error.code) {
          'camera_denied' => tr(
            '相机权限未获允许。请在系统设置中允许天枢使用相机，或粘贴邀请。',
            'Camera permission is not allowed. Allow Axis to use the camera in Settings, or paste the invitation.',
          ),
          'camera_unavailable' => tr(
            '相机未能启动或被中断。请关闭其他使用相机的应用后重试，或粘贴邀请。',
            'Camera could not start or was interrupted. Close other camera-using apps and retry, or paste the invitation.',
          ),
          'invalid_qr' => tr(
            '无法识别该二维码，请扫描 Mac 上最新的配对二维码。',
            'Could not read this QR. Scan the latest pairing QR on your Mac.',
          ),
          'unavailable' => tr(
            '扫码界面暂时无法打开，请返回天枢后重试，或粘贴邀请。',
            'Scanner cannot open right now. Return to Axis and retry, or paste the invitation.',
          ),
          _ => tr(
            '无法扫码。请重试或粘贴邀请。',
            'Could not scan. Try again or paste the invitation.',
          ),
        });
      }
    } on MissingPluginException {
      if (current()) {
        _sayScanError(
          tr(
            '此版本无法扫码，请粘贴邀请。',
            'Scanning is unavailable in this version. Paste the invitation.',
          ),
        );
      }
    } catch (_) {
      if (current()) {
        _invite.clear();
        _sayScanError(
          tr(
            '二维码不是有效的一次性邀请，或邀请已过期。',
            'This QR is not a valid one-time invitation, or it has expired.',
          ),
        );
      }
    } finally {
      if (current()) setState(() => _scanning = false);
    }
  }

  Future<void> _pair() async {
    if (_busy) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _restoreFeedback = false;
    _forgetScanned();
    final RemoteInvitation invite;
    try {
      invite = parseRemoteInvitation(_invite.text, now: _clock());
    } catch (_) {
      _invite.clear();
      _say(
        tr(
          '邀请无效或过期。请在 Mac 重新生成完整邀请。',
          'Invalid or expired invitation. Create a new one on Mac.',
        ),
      );
      return;
    }
    _invite.clear();
    final name = _name.text.trim(), remember = _remember;
    if (name.isEmpty || name.length > 64) {
      _say(
        tr(
          '请输入设备名称，再复制邀请。',
          'Enter a device name and copy the invitation again.',
        ),
      );
      return;
    }
    _clearTemporary();
    await _serial<void>((epoch) async {
      final session = widget.sessionFactory(invite.scope);
      _install(session);
      RemoteResponse pair;
      try {
        await session.open();
        if (!_current(epoch, session)) {
          await session.close();
          return;
        }
        pair = await session.pair(invite, name: name);
      } catch (error) {
        if (!_current(epoch, session)) return;
        final submitted = session.pairingMayHaveBeenSubmitted;
        final code = error is RemoteTransportException ? error.code : '';
        final retryablePreflight =
            !submitted &&
            (code == 'network_denied' || code == 'deadline') &&
            invite.isLiveAt(_clock());
        final notice = submitted
            ? tr(
                '配对结果尚未确认。请在 Mac 的手机与设备中检查是否出现新设备，不要重复原请求。',
                'Pairing result unconfirmed. Check your Mac’s device list; do not repeat the original request.',
              )
            : switch (code) {
                'network_denied' || 'deadline' => tr(
                  '尚未发送配对请求：连接 Mac 失败或超时。请检查本地网络权限和同一可信局域网（Mac 可用网线），再手动连接。',
                  'Pairing was not sent: connection to Mac failed or timed out. Check local-network permission and a shared trusted local network, then connect manually.',
                ),
                'trust_denied' || 'identity_denied' || 'redirect_denied' => tr(
                  '尚未发送配对请求：无法验证 Mac 的加密身份。请核对 Mac，重新生成邀请。',
                  'Pairing was not sent: Mac’s encrypted identity could not be verified. Check your Mac and generate a new invitation.',
                ),
                'invitation_expired' => tr(
                  '尚未发送配对请求：邀请已过期，请重新生成。',
                  'Pairing was not sent: invitation expired. Create a new one.',
                ),
                _ => tr(
                  '尚未发送配对请求：连接预检失败，请核对 Mac 后重新生成邀请。',
                  'Pairing was not sent: connection preflight failed. Check your Mac and create a new invitation.',
                ),
              };
        await _failed(epoch, message: notice);
        if (retryablePreflight &&
            _current(epoch) &&
            invite.isLiveAt(_clock())) {
          _stageInvitation(invite, ++_scanGeneration);
        }
        return;
      }
      if (!_current(epoch, session)) return;
      if (pair.status != 201) {
        await _failed(
          epoch,
          message: tr(
            '配对未成功，请在 Mac 重新生成邀请。',
            'Pairing not accepted. Create a new invitation on Mac.',
          ),
        );
        return;
      }
      final device = pair.body['device'] as Json;
      final record = RemoteCredentialRecord.fromJson({
        'version': 1,
        ...invite.scope.toJson(),
        'actorId': device['id'],
        'role': 'approver',
        'createdAt': device['createdAt'],
        'expiresAt': device['expiresAt'],
        'token': pair.body['token'],
      }, now: _clock());
      try {
        final state = await session.state();
        if (!record.isLiveAt(_clock())) {
          throw const RemoteCredentialException('expired');
        }
        await _acceptState(epoch, session, state);
      } catch (error) {
        if (_current(epoch, session)) {
          // Pairing already returned an exact, validated receipt. A transient
          // read failure must not force another actor-creating pairing. Keep
          // only that receipt in foreground memory; explicit restore rechecks
          // the same scope and actor before any access. No storage write/retry.
          final canReconnect =
              _foreground &&
              record.isLiveAt(_clock()) &&
              error is RemoteTransportException &&
              (error.code == 'network_denied' || error.code == 'deadline');
          if (canReconnect) _rememberTemporary(record);
          await _failed(
            epoch,
            message: canReconnect
                ? tr(
                    'Mac 已接受配对，但会话同步时网络中断。本次授权尚未保存；保持应用在前台，手动「重新连接（本次授权）」，不必重新扫码。',
                    'Mac accepted pairing, but the network interrupted session sync. This authorization has not been saved. Keep the app open and choose “Reconnect this authorization”; do not scan again.',
                  )
                : tr(
                    'Mac 已接受配对，但会话同步未完成。请在 Mac 检查设备列表；不要重复原邀请。',
                    'Mac accepted pairing, but session sync failed. Check the device list on Mac; do not repeat the invitation.',
                  ),
          );
        }
        return;
      }
      if (!_current(epoch, session)) return;
      if (!record.isLiveAt(_clock())) {
        await _disconnect(
          notice: _savedLoadFailure(const RemoteCredentialException('expired')),
        );
        return;
      }
      _rememberTemporary(record);
      if (remember) {
        try {
          await session.saveCredentials(_credentials, consent: true);
          if (_current(epoch, session) && _storageReady) {
            _say(
              tr(
                '已连接；授权已保存到本机钥匙串。',
                'Connected; authorization saved to this device’s Keychain.',
              ),
              informational: true,
            );
          }
        } catch (_) {
          if (_current(epoch, session)) {
            await _failed(
              epoch,
              message: tr(
                'Mac 已接受配对，但尚未确认授权已保存。请保持应用在前台，点击「重新连接（本次授权）」继续；不需要再次扫码。',
                'Mac accepted pairing, but authorization storage is unconfirmed. Keep the app open and choose “Reconnect this authorization”; do not scan again.',
              ),
            );
          }
        }
      }
    });
  }

  String _savedLoadFailure(Object error) {
    if (error is TimeoutException) {
      return tr(
        '读取本机已保存授权超时。请保持手机解锁后重试；不要重复扫码。',
        'Reading saved authorization timed out. Keep the phone unlocked and retry; do not scan again.',
      );
    }
    final message = switch (error is RemoteCredentialException
        ? error.code
        : '') {
      'expired' => tr(
        '旧版授权已过期（24 小时）或手机日期时间异常。若系统时间正确，请在 Mac「手机与设备」检查旧设备并发起一次新授权。旧版授权无法续期，不必反复扫码或删除旧记录。',
        'Legacy authorization expired (24 hours), or the phone date and time are invalid. If the clock is correct, check the original device under Phone & devices on Mac and request a new authorization once. Legacy authorization cannot be renewed; do not repeatedly scan or delete the old record.',
      ),
      'locked' => tr(
        '系统钥匙串当前被锁定。请保持手机解锁，再使用已保存授权；不需要扫码。',
        'The system Keychain is locked. Keep the phone unlocked and try saved authorization again; do not scan.',
      ),
      'conflict' => tr(
        '本机已保存授权记录发生冲突。请先在 Mac 检查旧设备，不要重复扫码或随意移除授权。',
        'Saved authorization records conflict. Check the old device on Mac; do not rescan or remove authorization casually.',
      ),
      'corrupt' || 'invalid_input' => tr(
        '本机已保存授权无法校验（记录格式或安全属性不符合预期）。请先在 Mac 检查旧设备，不要重复扫码或随意移除授权。',
        'Saved authorization cannot be validated (record format or security attributes differ). Check the old device on Mac; do not rescan or remove authorization casually.',
      ),
      'unavailable' => tr(
        '系统钥匙串暂不可用，尚未连接 Mac。请保持手机解锁后重试；不要重复扫码。',
        'The system Keychain is unavailable; Mac has not been contacted. Keep the phone unlocked and retry; do not scan again.',
      ),
      _ => tr(
        '无法读取本机已保存授权（钥匙串读取失败），尚未连接 Mac。请检查后重试；不要重复扫码。',
        'Unable to read saved authorization (Keychain read failed); Mac has not been contacted. Check and retry; do not scan again.',
      ),
    };
    final stage = error is RemoteCredentialException ? error.stage : null;
    if (stage == null || !isSafeRemoteCredentialStage(stage)) return message;
    // Only a native allowlisted stage, never native message/details or data.
    return '$message ${tr('诊断阶段：', 'Diagnostic stage: ')}$stage。';
  }

  String _restoreConnectionFailure(Object error, {required bool beforeBearer}) {
    final code = error is RemoteTransportException ? error.code : '';
    return switch (code) {
      'network_denied' || 'deadline' => tr(
        beforeBearer
            ? '已读取授权，但无法连接 Mac 或连接超时（尚未提交授权）。请检查同一可信局域网、本地网络权限及 Mac 连接状态。'
            : '已读取授权，但与 Mac 同步时网络失败或超时。请检查网络后手动重连，不需要重复扫码。',
        beforeBearer
            ? 'Authorization read, but connecting to Mac failed or timed out (not submitted). Check the shared trusted local network, local network permission, and Mac connection.'
            : 'Authorization read, but syncing with Mac failed or timed out. Check the network and explicitly reconnect; do not scan again.',
      ),
      'trust_denied' || 'identity_denied' || 'redirect_denied' => tr(
        '已读取授权，但无法验证 Mac 的加密身份。请先核对原 Mac 和连接范围；不要重复扫码。',
        'Authorization read, but Mac’s encrypted identity could not be verified. Check the original Mac and connection scope; do not scan again.',
      ),
      'actor_denied' => tr(
        'Mac 的授权身份或会话状态未通过验证。请先在 Mac 的手机与设备检查原授权，勿重复配对。',
        'Mac authorization identity or session state could not be verified. Check the original authorization under Phone & devices; do not pair repeatedly.',
      ),
      _ => tr(
        beforeBearer
            ? '已读取授权，但连接 Mac 的身份预检失败。请核对 Mac 后手动重试；不要重复扫码。'
            : 'Mac 重连后的会话同步失败。原授权保留，请手动重连或在 Mac 检查原设备。',
        beforeBearer
            ? 'Authorization read, but Mac identity preflight failed. Check Mac and retry explicitly; do not scan again.'
            : 'Session sync after reconnect failed. Original authorization retained; reconnect explicitly or check the original device on Mac.',
      ),
    };
  }

  bool _restoreInvalidatesTemporary(Object error) =>
      !(error is RemoteTransportException &&
          (error.code == 'network_denied' || error.code == 'deadline'));

  Future<void> _restore({required bool temporary}) async {
    if (_busy) return;
    _restoreFeedback = true;
    if (_scanned) {
      _forgetScanned();
      _invite.clear();
    }
    await _serial<void>((epoch) async {
      RemoteCredentialRecord? record;
      try {
        record = temporary
            ? _temporary
            : await _credentials.load().timeout(const Duration(seconds: 7));
      } catch (error) {
        if (_current(epoch)) _say(_savedLoadFailure(error));
        return;
      }
      if (!_current(epoch)) return;
      if (record == null) {
        _say(
          tr(
            temporary
                ? '本次临时授权已失效，请先试用已保存授权。'
                : '本机没有已保存授权。首次配对时需勾选记住本机授权；请先在 Mac 检查已有设备，再决定是否新配对。',
            temporary
                ? 'This temporary authorization is no longer available. Try saved authorization first.'
                : 'No saved authorization on this device. Choose Remember this device on initial pairing; check existing devices on Mac before pairing again.',
          ),
          informational: true,
        );
        return;
      }
      if (!record.isLiveAt(_clock())) {
        if (temporary) _clearTemporary();
        _say(_savedLoadFailure(const RemoteCredentialException('expired')));
        return;
      }
      if (!temporary) _clearTemporary();
      final session = widget.sessionFactory(record.scope);
      _install(session);
      if (temporary) _restoringTemporarySession = session;
      try {
        await session.open();
      } catch (error) {
        if (_current(epoch, session)) {
          if (temporary && _restoreInvalidatesTemporary(error)) {
            _clearTemporary();
          }
          await _failed(
            epoch,
            message: _restoreConnectionFailure(error, beforeBearer: true),
          );
        }
        return;
      }
      if (!_current(epoch, session)) {
        await session.close();
        return;
      }
      try {
        final state = await session.restoreCredentials(_LoadedRecord(record));
        if (!_current(epoch, session)) return;
        if (state != null && [401, 403, 409].contains(state.status)) {
          if (temporary) _clearTemporary();
          await _failed(
            epoch,
            message: tr(
              'Mac 拒绝原授权（可能已撤销、过期或连接范围变化）。请先检查原设备，不要重复扫码。',
              'Mac rejected the original authorization (possibly revoked, expired or scope changed). Check the original device; do not scan again.',
            ),
          );
          return;
        }
        if (state == null) throw const RemoteTransportException('actor_denied');
        if (!record.isLiveAt(_clock())) {
          throw const RemoteCredentialException('expired');
        }
        await _acceptState(epoch, session, state);
      } catch (error) {
        if (_current(epoch, session)) {
          if (temporary && _restoreInvalidatesTemporary(error)) {
            _clearTemporary();
          }
          await _failed(
            epoch,
            message: error is RemoteCredentialException
                ? _savedLoadFailure(error)
                : _restoreConnectionFailure(error, beforeBearer: false),
          );
        }
        return;
      }
      if (_current(epoch, session)) {
        if (!record.isLiveAt(_clock())) {
          await _disconnect(
            notice: _savedLoadFailure(
              const RemoteCredentialException('expired'),
            ),
          );
          return;
        }
        _rememberTemporary(record);
      }
    });
  }

  Future<bool> _confirm(String title, String text, String button) async {
    if (_modal) return false;
    _modal = true;
    try {
      return await showDialog<bool>(
            context: context,
            builder: (ctx) {
              _modalContext = ctx;
              return AlertDialog(
                title: Text(title),
                content: SingleChildScrollView(child: Text(text)),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: Text(tr('取消', 'Cancel')),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(button),
                  ),
                ],
              );
            },
          ) ==
          true;
    } finally {
      _modal = false;
      _modalContext = null;
    }
  }

  Future<void> _forget() async {
    final epoch = _epoch;
    final confirm = await _confirm(
      tr('忘记本机授权？', 'Forget local authorization?'),
      tr(
        '仅移除本机钥匙串凭据，不撤销 Mac 的设备。未确认请求可能需要原授权才能恢复，记录不会删除。',
        'Removes the local Keychain credential, not Mac enrollment. Pending requests may need the original authorization; records are retained.',
      ),
      tr('忘记授权', 'Forget authorization'),
    );
    if (!confirm || !_current(epoch) || _busy) return;
    _restoreFeedback = false;
    await _serial<void>((epoch) async {
      try {
        await _credentials
            .forget(confirm: true)
            .timeout(const Duration(seconds: 7));
      } catch (_) {
        if (_current(epoch)) {
          _say(
            tr(
              '无法确认本机授权是否移除。不会自动重试，请手动检查。',
              'Could not confirm removal of local authorization. No automatic retry; check explicitly.',
            ),
          );
        }
        return;
      }
      if (_current(epoch)) {
        await _disconnect(
          notice: tr(
            '已忘记本机授权；Mac 上的设备未撤销。',
            'Local authorization forgotten; Mac device not revoked.',
          ),
        );
      }
    });
  }

  // Reject malformed nested fields the shared workbench dereferences.
  Json _safeSnapshot(RemoteResponse response) {
    if (response.status != 200) {
      throw const RemoteTransportException('actor_denied');
    }
    final raw = response.body, wb = response.body['workbench'] as Json;
    bool id(Object? v) =>
        v is String && RegExp(r'^[a-zA-Z0-9-]{1,128}$').hasMatch(v);
    List<Json> list(String k) => (wb[k] as List).cast<Json>();
    final projectIds = <String>{}, sessionIds = <String>{};
    for (final p in list('projects')) {
      if (!id(p['id']) ||
          p['name'] is! String ||
          !projectIds.add(p['id'] as String)) {
        throw const FormatException('Invalid workspace');
      }
    }
    for (final s in list('sessions')) {
      if (!id(s['id']) ||
          !projectIds.contains(s['projectId']) ||
          s['title'] is! String ||
          s['messageCount'] is! int ||
          (s['messageCount'] as int) < 0 ||
          s['pendingCount'] is! int ||
          (s['pendingCount'] as int) < 0 ||
          !sessionIds.add(s['id'] as String)) {
        throw const FormatException('Invalid workspace');
      }
    }
    final selected = wb['selectedSessionId'];
    if (selected != null && !sessionIds.contains(selected)) {
      throw const FormatException('Invalid workspace');
    }
    final mids = <String>{}, aids = <String>{};
    for (final m in list('messages')) {
      if (selected == null ||
          !id(m['id']) ||
          m['body'] is! String ||
          !['user', 'assistant', 'system'].contains(m['role']) ||
          m['sessionId'] != selected ||
          !mids.add(m['id'] as String)) {
        throw const FormatException('Invalid workspace');
      }
    }
    for (final a in list('actions')) {
      if (selected == null ||
          !id(a['id']) ||
          a['sessionId'] != selected ||
          !aids.add(a['id'] as String) ||
          !['pending', 'succeeded', 'rejected'].contains(a['status']) ||
          a['title'] is! String ||
          a['description'] is! String) {
        throw const FormatException('Invalid workspace');
      }
    }
    return raw;
  }

  Future<void> _acceptState(
    int epoch,
    RemoteSession session,
    RemoteResponse reply, {
    bool passive = false,
  }) async {
    if (!_current(epoch, session)) return;
    if (!session.isActorVerified) {
      throw const RemoteTransportException('actor_denied');
    }
    final snapshot = _safeSnapshot(reply);
    if (_snapshot != null &&
        (snapshot["sequence"] as int) < (_snapshot!["sequence"] as int)) {
      throw const RemoteTransportException("response_denied");
    }
    if (!session.historyCapabilityChecked) {
      await session.discoverHistory();
      if (!_current(epoch, session)) return;
    }
    // Publish snapshot and recovery readiness atomically. The previous
    // verified view remains unchanged while the read-only check is pending;
    // all explicit operations wait for this flight before revalidation.
    List<RemoteOutboxEntry>? pending;
    try {
      pending = await _durable!.pending();
    } catch (_) {
      // A real verification failure remains a truthful read-only state.
    }
    if (!_current(epoch, session)) return;
    // Don't remove meaningful foreground receipts/error notices on every
    // silent, successful poll. Clear them on an explicit refresh, a new
    // selection/recovery state, or recovery from a real readiness failure.
    final preserveNotice =
        passive &&
        _fresh &&
        _storageReady &&
        pending != null &&
        _selected == snapshot['workbench']['selectedSessionId'] &&
        pending.length == _pending.length &&
        _pending.every(pending.contains);
    setState(() {
      _snapshot = snapshot;
      _fresh = true;
      _storageReady = pending != null;
      if (pending != null) {
        _pending = pending;
        _notRecorded.retainAll(pending.map((e) => e.requestId));
        if (!preserveNotice) {
          _notice = '';
          _informational = true;
        }
      } else {
        _notRecorded.clear();
        _informational = false;
        _notice = tr(
          '恢复记录未核实，暂时只读。请刷新，不会覆盖已有记录。',
          'Recovery records unverified; read-only. Refresh; existing records are retained.',
        );
      }
    });
  }

  Future<void> _sync(
    int epoch, {
    String? selection,
    bool passive = false,
  }) async {
    final session = _session;
    if (session == null || session.isClosed) {
      throw const RemoteTransportException('closed');
    }
    final reply = await session.state(sessionId: selection ?? _selected);
    if (_current(epoch, session)) {
      await _acceptState(epoch, session, reply, passive: passive);
    }
  }

  Future<void> _refresh({String? selection}) async {
    await _serial<void>((epoch) => _sync(epoch, selection: selection));
  }

  Future<AxisHistoryPage> _loadOlderHistory(
    String target,
    int cursor,
    int limit,
  ) async {
    final session = _session, actor = _session?.actorId, epoch = _epoch;
    bool current() =>
        session != null &&
        _current(epoch, session) &&
        session.actorId == actor &&
        !session.isClosed &&
        _selected == target &&
        _fresh &&
        _foreground &&
        !_showRecovery;
    if (_busy || _modal || !current() || !session!.historySupported) {
      throw const AxisApiError(
        409,
        'history_scope_changed',
        'History context changed.',
      );
    }
    final result = await _serial<AxisHistoryPage>((operationEpoch) async {
      if (operationEpoch != epoch || !current()) {
        throw const AxisApiError(
          409,
          'history_scope_changed',
          'History context changed.',
        );
      }
      final page = await session.history(target, cursor, limit);
      if (!current()) {
        throw const AxisApiError(
          409,
          'history_scope_changed',
          'History context changed.',
        );
      }
      return page;
    }, historyRead: true);
    if (result == null || !current()) {
      throw const AxisApiError(
        409,
        'history_scope_changed',
        'History context changed.',
      );
    }
    return result;
  }

  Future<void> _afterMutation(
    int epoch,
    String note, {
    bool informational = false,
  }) async {
    if (!_current(epoch)) return;
    try {
      await _sync(epoch);
      if (_current(epoch) && _storageReady) {
        _say(note, informational: informational);
      }
    } catch (_) {
      if (_current(epoch)) {
        await _failed(
          epoch,
          message: '$note ${tr('请重新连接或刷新。', 'Reconnect or refresh.')}',
        );
      }
    }
  }

  Future<MutationOutcome<bool>> _send(
    String target,
    String body,
    String key,
  ) async {
    // Any retained original is handled only from explicit recovery UI.
    if (!_canWrite ||
        target != _selected ||
        _uncertainMessageKeys.contains(key)) {
      return const MutationOutcome.unknown();
    }
    final session = _session!, actor = _session!.actorId, intentEpoch = _epoch;
    var entered = false;
    final result = await _serial<MutationOutcome<bool>>((epoch) async {
      entered = true;
      if (epoch != intentEpoch ||
          !_current(epoch, session) ||
          session.actorId != actor ||
          !_writeReady ||
          target != _selected ||
          _uncertainMessageKeys.contains(key)) {
        // Nothing was submitted. Leave the original draft in the workbench,
        // and do not turn a preflight denial into an unknown.
        return const MutationOutcome.rejected();
      }
      try {
        final outcome = await _durable!.sendMessage(
          target: target,
          requestId: key,
          text: body,
        );
        if (!_current(epoch)) return const MutationOutcome.unknown();
        final committed = outcome.status == RemoteDurableStatus.committed;
        await _afterMutation(
          epoch,
          committed
              ? (outcome.pendingMetadata
                    ? tr(
                        '消息已确认，但恢复记录尚未清理。请查询后继续。',
                        'Message confirmed; recovery record remains. Look it up before continuing.',
                      )
                    : tr('消息已由主机确认。', 'Message confirmed by Mac.'))
              : tr('主机拒绝本次请求。', 'Mac rejected this request.'),
          informational: committed,
        );
        return committed
            ? const MutationOutcome.confirmed(true)
            : const MutationOutcome.rejected();
      } catch (error) {
        // Durable gate wraps every possible host submission failure as
        // outcome_unknown. Other outbox failures occur before submission.
        final knownBeforeDispatch =
            error is RemoteOutboxException && error.code != 'outcome_unknown';
        if (_current(epoch)) {
          if (!knownBeforeDispatch) _uncertainMessageKeys.add(key);
          await _afterMutation(
            epoch,
            knownBeforeDispatch
                ? tr(
                    '本次消息没有提交；请核实恢复记录后重试。',
                    'Message not submitted; check recovery records before retrying.',
                  )
                : tr(
                    '发送结果未知。请查询原请求，不要重新发送。',
                    'Message outcome unknown. Look up the original; do not send again.',
                  ),
          );
        }
        return knownBeforeDispatch
            ? const MutationOutcome.rejected()
            : const MutationOutcome.unknown();
      }
    });
    // Cancellation while merely waiting on a poll never entered the
    // submission path. Preserve the unsent draft without inventing ambiguity.
    return result ??
        (entered
            ? const MutationOutcome.unknown()
            : const MutationOutcome.rejected());
  }

  bool _validAction(Json a) => remoteApprovalCanDecide(a, _selected);

  RemoteApprovalPresentation _approvalPresentation(Json a) =>
      RemoteApprovalPresentation(
        record: a,
        selectedSession: _selected,
        fresh: _fresh,
        unconfirmed: _pending.any(
          (e) => e.kind == RemoteOutboxKind.decision && e.target == a['id'],
        ),
        storageReady: _storageReady,
        canWrite: _canWrite,
        english: widget.english,
      );

  Future<bool> _confirmApproval(Json a, String choice) async {
    if (_modal || !_canWrite || !_validAction(a)) return false;
    _modal = true;
    try {
      final presentation = _approvalPresentation(a);
      return await showDialog<bool>(
            context: context,
            builder: (ctx) {
              _modalContext = ctx;
              return AlertDialog(
                key: const ValueKey('remote-decision-confirmation'),
                title: Text(
                  choice == 'approve'
                      ? tr('确认批准', 'Confirm approval')
                      : tr('确认拒绝', 'Confirm rejection'),
                ),
                content: SingleChildScrollView(
                  child: _RemoteApprovalEvidence(
                    presentation: presentation,
                    choice: choice,
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: Text(tr('取消', 'Cancel')),
                  ),
                  FilledButton(
                    key: const ValueKey('remote-confirm-decision'),
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(
                      choice == 'approve'
                          ? tr('批准此项', 'Approve this action')
                          : tr('拒绝此项', 'Reject this action'),
                    ),
                  ),
                ],
              );
            },
          ) ==
          true;
    } finally {
      _modal = false;
      _modalContext = null;
    }
  }

  Future<void> _showApprovalDetails(Json a) async {
    if (_modal) return;
    _modal = true;
    final presentation = _approvalPresentation(a);
    try {
      await showDialog<void>(
        context: context,
        builder: (ctx) {
          _modalContext = ctx;
          return AlertDialog(
            key: const ValueKey('remote-approval-details'),
            title: Text(tr('审批证据', 'Approval evidence')),
            content: SingleChildScrollView(
              child: _RemoteApprovalEvidence(presentation: presentation),
            ),
            actions: [
              TextButton(
                key: const ValueKey('remote-close-approval-details'),
                onPressed: () => Navigator.pop(ctx),
                child: Text(tr('关闭', 'Close')),
              ),
            ],
          );
        },
      );
    } finally {
      _modal = false;
      _modalContext = null;
    }
  }

  Future<void> _decide(Json a, String choice) async {
    if (!_canWrite || !_validAction(a)) return;
    final epoch = _epoch,
        session = _session!,
        actor = _session!.actorId,
        target = a['id'] as String,
        rev = a['revision'] as int,
        digest = a['digest'] as String;
    final confirm = await _confirmApproval(a, choice);
    if (!confirm || !_current(epoch) || !_canWrite) return;
    bool intentMatches() {
      if (!_current(epoch, session) ||
          session.actorId != actor ||
          !_writeReady) {
        return false;
      }
      final current = (_snapshot!['workbench']['actions'] as List)
          .cast<Json>()
          .where((a) => a['id'] == target);
      return current.length == 1 &&
          _validAction(current.single) &&
          current.single['revision'] == rev &&
          current.single['digest'] == digest;
    }

    if (!intentMatches()) {
      _say(tr('审批已变化，请重新查看。', 'Approval changed. Review again.'));
      return;
    }
    await _serial<void>((epoch) async {
      // An intervening background read may have invalidated the confirmed
      // action or recovery readiness. Never dispatch its stale binding, and
      // retain a real connection/outbox error instead of overwriting it.
      if (!intentMatches()) {
        if (_current(epoch, session) && _writeReady) {
          _say(tr('审批已变化，请重新查看。', 'Approval changed. Review again.'));
        }
        return;
      }
      try {
        final outcome = await _durable!.decide(
          target: target,
          requestId: newDecisionId(),
          revision: rev,
          digest: digest,
          choice: choice,
        );
        if (!_current(epoch)) return;
        final committed = outcome.status == RemoteDurableStatus.committed;
        await _afterMutation(
          epoch,
          committed
              ? (outcome.pendingMetadata
                    ? tr(
                        '审批已确认，但恢复记录尚未清理。请查询后继续。',
                        'Decision confirmed; recovery record remains. Look it up before continuing.',
                      )
                    : tr('主机已确认审批结果。', 'Mac confirmed the decision.'))
              : tr('主机拒绝本次审批。', 'Mac rejected this decision.'),
          informational: committed,
        );
      } catch (_) {
        if (_current(epoch)) {
          await _afterMutation(
            epoch,
            tr(
              '审批结果未知，请查询原请求，不要作出相反决定。',
              'Decision unknown. Look up the original; do not issue the opposite decision.',
            ),
          );
        }
      }
    });
  }

  Future<void> _recover(
    RemoteOutboxEntry entry, {
    bool retry = false,
    String? text,
  }) async {
    if (!_canRecover || !_pending.contains(entry)) return;
    final session = _session!, intentEpoch = _epoch;
    await _serial<void>((epoch) async {
      if (epoch != intentEpoch ||
          !_current(epoch, session) ||
          session.actorId != entry.scope.actorId ||
          session.scope != entry.scope.scope ||
          !_recoverReady ||
          !_pending.contains(entry) ||
          (retry &&
              (!_notRecorded.contains(entry.requestId) ||
                  (entry.kind == RemoteOutboxKind.decision &&
                      _retryAction(entry) == null)))) {
        return;
      }
      final outcome = retry
          ? await _durable!.retryOriginal(
              entry,
              confirmedOriginal: true,
              messageText: text,
            )
          : await _durable!.recover(entry);
      if (!_current(epoch)) return;
      if (outcome.status == RemoteDurableStatus.notRecorded) {
        setState(() => _notRecorded.add(entry.requestId));
        _say(
          tr(
            '尚未记录；只有确认原内容后才能重试原请求。',
            'Not recorded; confirm original intent before retry.',
          ),
        );
      } else if (outcome.status == RemoteDurableStatus.committed) {
        setState(() {
          _notRecorded.remove(entry.requestId);
          _uncertainMessageKeys.remove(entry.requestId);
          _workbenchGeneration++;
        });
        await _afterMutation(
          epoch,
          outcome.pendingMetadata
              ? tr(
                  '主机已确认原请求，但恢复记录尚未清理。',
                  'Mac confirmed the original; recovery record remains.',
                )
              : tr('主机已确认原请求。', 'Mac confirmed the original request.'),
          informational: true,
        );
      } else {
        _say(
          tr(
            '原请求存在冲突，保留记录，不会重试。',
            'Original request conflicts; retained without retry.',
          ),
        );
      }
    });
  }

  Json? _retryAction(RemoteOutboxEntry entry) {
    if (entry.kind != RemoteOutboxKind.decision || _snapshot == null) {
      return null;
    }
    final matches = (_snapshot!['workbench']['actions'] as List)
        .cast<Json>()
        .where(
          (a) =>
              a['id'] == entry.target &&
              _validAction(a) &&
              a['revision'] == entry.revision &&
              a['digest'] == entry.digest,
        );
    return matches.length == 1 ? matches.single : null;
  }

  Future<void> _retry(RemoteOutboxEntry entry) async {
    if (!_canRecover || !_notRecorded.contains(entry.requestId) || _modal) {
      return;
    }
    final epoch = _epoch, message = entry.kind == RemoteOutboxKind.message;
    final action = message ? null : _retryAction(entry);
    if (!message && action == null) {
      _say(
        tr(
          '请返回原会话，查看仍待审批的原请求；无法确认目标时只能查询。',
          'Return to the original conversation and review the pending action. Without its exact binding, lookup only.',
        ),
      );
      return;
    }
    _modal = true;
    ({bool confirm, String? text})? result;
    try {
      result = await showDialog<({bool confirm, String? text})>(
        context: context,
        builder: (ctx) {
          _modalContext = ctx;
          return _OriginalRetryDialog(
            entry: entry,
            english: widget.english,
            action: action,
          );
        },
      );
    } finally {
      _modal = false;
      _modalContext = null;
    }
    if (result?.confirm == true &&
        _current(epoch) &&
        _canRecover &&
        _pending.contains(entry) &&
        _notRecorded.contains(entry.requestId) &&
        (message || _retryAction(entry) != null)) {
      await _recover(entry, retry: true, text: result!.text);
    }
  }

  Widget _approval(
    Json a, {
    required bool groupStart,
    required RemoteApprovalGroup group,
  }) {
    final presentation = _approvalPresentation(a);
    final colors = Theme.of(context).colorScheme;
    final type = Theme.of(context).textTheme;
    final attention = presentation.pending || presentation.unconfirmed;
    final statusColor =
        presentation.unconfirmed ||
            !presentation.fresh ||
            (presentation.pending && !presentation.locallyReviewable) ||
            (!presentation.pending && !presentation.confirmedResult)
        ? colors.error
        : presentation.pending
        ? colors.primary
        : colors.onSurfaceVariant;
    final groupLabel = switch (group) {
      RemoteApprovalGroup.original => tr(
        '原请求待核实',
        'Original requests to check',
      ),
      RemoteApprovalGroup.pending => tr('待处理请求', 'Requests needing attention'),
      RemoteApprovalGroup.history => tr('处理历史', 'Decision history'),
    };
    return Column(
      key: ValueKey('remote-approval-${a['id']}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (groupStart)
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 4, 6, 5),
            child: Text(
              groupLabel,
              style: type.titleSmall?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 7),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      presentation.unconfirmed ||
                              !presentation.fresh ||
                              (presentation.pending &&
                                  !presentation.locallyReviewable) ||
                              (!presentation.pending &&
                                  !presentation.confirmedResult)
                          ? Icons.help_outline
                          : presentation.pending
                          ? Icons.rule
                          : presentation.successfulResult
                          ? Icons.check_circle_outline
                          : Icons.block_outlined,
                      size: 16,
                      color: statusColor,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        presentation.statusLabel,
                        key: ValueKey('remote-approval-status-${a['id']}'),
                        style: type.labelMedium?.copyWith(
                          color: statusColor,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  presentation.summaryTitle,
                  maxLines: attention ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                  style: type.titleSmall,
                ),
                const SizedBox(height: 5),
                if (attention &&
                    presentation.marker &&
                    !presentation.unconfirmed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Text(
                      presentation.operationScope,
                      style: type.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                Text(
                  presentation.resultSummary,
                  key: ValueKey('remote-approval-summary-${a['id']}'),
                  style: type.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                if (presentation.showDecisionActions &&
                    !presentation.decisionEnabled &&
                    presentation.resultSummary != presentation.disabledReason)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      presentation.disabledReason,
                      style: type.bodySmall?.copyWith(color: colors.error),
                    ),
                  ),
                if (presentation.showDecisionActions)
                  Padding(
                    padding: const EdgeInsets.only(top: 9),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        OutlinedButton(
                          key: ValueKey('remote-reject-${a['id']}'),
                          onPressed: presentation.decisionEnabled
                              ? () => _decide(a, 'reject')
                              : null,
                          child: Text(tr('拒绝', 'Reject')),
                        ),
                        FilledButton(
                          key: ValueKey('remote-approve-${a['id']}'),
                          onPressed: presentation.decisionEnabled
                              ? () => _decide(a, 'approve')
                              : null,
                          child: Text(tr('批准', 'Approve')),
                        ),
                      ],
                    ),
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: ValueKey('remote-approval-details-${a['id']}'),
                    onPressed: _busy ? null : () => _showApprovalDetails(a),
                    icon: const Icon(Icons.info_outline, size: 16),
                    label: Text(tr('查看审批证据', 'View approval evidence')),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _connectionNotice(TextTheme theme, ColorScheme colors) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Semantics(
      liveRegion: true,
      child: Text(
        _notice,
        key: const ValueKey('remote-connection-notice'),
        style: theme.bodySmall?.copyWith(
          color: _informational ? colors.onSurface : colors.error,
        ),
      ),
    ),
  );

  void _selectConnectionJourney(bool newDevice) {
    if (_busy || _newDevice == newDevice) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _newDevice = newDevice);
  }

  Widget _connectionJourneys() => Row(
    children: [
      for (final entry in [
        (false, 'remote-journey-restore', tr('已有授权', 'Reconnect')),
        (true, 'remote-journey-new', tr('首次配对', 'First pairing')),
      ]) ...[
        if (entry.$1) const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            selected: _newDevice == entry.$1,
            child: OutlinedButton(
              key: ValueKey(entry.$2),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 44),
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
              onPressed: _busy
                  ? null
                  : () => _selectConnectionJourney(entry.$1),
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

  List<Widget> _restoreJourney(bool temporary, ThemeData theme) => [
    Text(
      tr('重新连接原授权', 'Reconnect an existing authorization'),
      style: theme.textTheme.titleMedium,
    ),
    const SizedBox(height: 5),
    Text(
      tr(
        '已经配对？优先重连原授权，不需要重新扫码。点击按钮后才读取已保存授权。',
        'Already paired? Reconnect the original authorization without scanning again. Saved authorization is read only after you tap.',
      ),
      style: theme.textTheme.bodySmall,
    ),
    const SizedBox(height: 12),
    if (temporary) ...[
      FilledButton(
        key: const ValueKey('remote-restore-temporary'),
        onPressed: _busy ? null : () => _restore(temporary: true),
        child: Text(tr('重新连接（本次授权）', 'Reconnect this authorization')),
      ),
      const SizedBox(height: 6),
    ],
    if (temporary)
      OutlinedButton.icon(
        key: const ValueKey('remote-restore-saved'),
        onPressed: _busy ? null : () => _restore(temporary: false),
        icon: const Icon(Icons.link),
        label: Text(tr('使用已保存授权', 'Use saved authorization')),
      )
    else
      FilledButton.icon(
        key: const ValueKey('remote-restore-saved'),
        onPressed: _busy ? null : () => _restore(temporary: false),
        icon: const Icon(Icons.link),
        label: Text(tr('使用已保存授权', 'Use saved authorization')),
      ),
    const SizedBox(height: 16),
    Text(
      tr(
        '首次使用？选择上方「首次配对」。重连失败时请先在 Mac 查看原授权，避免重复创建记录。',
        'First time? Choose First pairing above. If reconnect fails, check the original authorization on Mac before creating another.',
      ),
      style: theme.textTheme.bodySmall,
    ),
    const Divider(height: 24),
    Align(
      alignment: Alignment.centerLeft,
      child: TextButton(
        key: const ValueKey('remote-forget'),
        onPressed: _busy ? null : _forget,
        child: Text(tr('忘记本机授权', 'Forget local authorization')),
      ),
    ),
    Text(
      tr(
        '仅忘记本机凭据，不撤销 Mac 授权。',
        'Forgets the local credential only; does not revoke Mac authorization.',
      ),
      style: theme.textTheme.bodySmall,
    ),
  ];

  List<Widget> _pairJourney(ThemeData theme) => [
    Text(
      tr('首次配对 / 新授权', 'First pairing / new authorization'),
      style: theme.textTheme.titleMedium,
    ),
    const SizedBox(height: 6),
    Text(
      tr(
        '在 Mac 天枢的设置 → 手机与设备中开启连接服务，并生成一次性邀请。重复配对会创建新的授权记录。',
        'In Axis on Mac, open Settings → Phone & devices, enable the connection service, and generate a one-time invitation. Pairing again creates another authorization record.',
      ),
      style: theme.textTheme.bodySmall,
    ),
    const SizedBox(height: 12),
    FilledButton.tonalIcon(
      key: const ValueKey('remote-scan-qr'),
      onPressed: _busy ? null : _scanInvite,
      icon: const Icon(Icons.qr_code_scanner),
      label: Text(tr('扫描配对二维码', 'Scan pairing QR')),
      style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
    ),
    const SizedBox(height: 4),
    Text(
      tr(
        '只扫描你自己信任的 Mac 上 Axis 显示的二维码。',
        'Only scan the QR shown by Axis on your own trusted Mac.',
      ),
      style: theme.textTheme.bodySmall,
    ),
    if (_scanning)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          tr('正在打开相机…', 'Opening camera…'),
          key: const ValueKey('remote-scan-opening'),
          style: theme.textTheme.bodySmall,
        ),
      ),
    if (_scanNotice.isNotEmpty)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Semantics(
          liveRegion: true,
          child: Text(
            _scanNotice,
            key: const ValueKey('remote-scan-notice'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.error,
            ),
          ),
        ),
      ),
    const SizedBox(height: 16),

    Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        key: const ValueKey('remote-manual-invitation'),
        onPressed: _busy
            ? null
            : () {
                if (_manualInvitation) {
                  FocusManager.instance.primaryFocus?.unfocus();
                }
                setState(() => _manualInvitation = !_manualInvitation);
              },
        icon: Icon(
          _manualInvitation ? Icons.expand_less : Icons.content_paste_outlined,
          size: 16,
        ),
        label: Text(
          _manualInvitation
              ? tr('收起手动输入', 'Hide manual entry')
              : tr('手动粘贴邀请', 'Paste invitation manually'),
        ),
      ),
    ),
    if (_manualInvitation) ...[
      TextField(
        key: const ValueKey('remote-invitation'),
        controller: _invite,
        onChanged: (_) => setState(_forgetScanned),
        enabled: !_busy,
        obscureText: true,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        maxLines: 1,
        inputFormatters: [
          FilteringTextInputFormatter.singleLineFormatter,
          LengthLimitingTextInputFormatter(2048),
        ],
        decoration: InputDecoration(
          labelText: tr('一次性邀请', 'One-time invitation'),
          hintText: tr('粘贴 Mac 生成的完整邀请', 'Paste full invitation from Mac'),
          prefixIcon: const Icon(Icons.key_outlined),
        ),
      ),
    ],
    if (_candidateEndpoint case final endpoint?)
      Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          tr(
            '已识别邀请：$endpoint。确认是你的 Mac 后再配对。',
            'Invitation recognized: $endpoint. Confirm this is your Mac before pairing.',
          ),
          key: ValueKey(
            _scanned ? 'remote-scanned-endpoint' : 'remote-manual-endpoint',
          ),
          style: theme.textTheme.bodySmall,
        ),
      ),

    if (_manualInvitation || _scanned || _invite.text.isNotEmpty) ...[
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('remote-device-name'),
        controller: _name,
        onChanged: (_) => setState(() => _nameEdited = true),
        enabled: !_busy,
        maxLength: 64,
        maxLines: 1,
        decoration: InputDecoration(
          labelText: tr('设备名称', 'Device name'),
          counterText: '',
        ),
      ),
      CheckboxListTile(
        key: const ValueKey('remote-remember'),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: _remember,
        onChanged: _busy ? null : (v) => setState(() => _remember = v == true),
        title: Text(tr('记住本机授权', 'Remember this device')),
        subtitle: Text(
          tr(
            '保存在系统钥匙串，24 小时内可手动重连。不勾选时，退出后本次授权不保留。',
            'Saved to Keychain for manual reconnect within 24 hours. Without this, exiting discards this authorization.',
          ),
        ),
      ),
      const SizedBox(height: 8),
      FilledButton(
        key: const ValueKey('remote-pair'),
        onPressed: _busy || _invite.text.isEmpty || _name.text.trim().isEmpty
            ? null
            : _pair,
        child: Text(tr('配对并连接', 'Pair and connect')),
      ),
    ],
  ];

  Widget _connection() {
    final theme = Theme.of(context),
        temporary = _temporary?.isLiveAt(_clock()) == true;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: ListView(
          controller: _connectionScroll,
          padding: const EdgeInsets.fromLTRB(22, 24, 22, 24),
          children: [
            Row(
              children: [
                Image.asset(
                  'assets/axis_mark.png',
                  width: 40,
                  height: 40,
                  errorBuilder: (_, _, _) =>
                      const Icon(Icons.hub_outlined, size: 40),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    tr('连接你的 Mac', 'Connect to your Mac'),
                    style: theme.textTheme.headlineSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              tr(
                '当前仅支持同一可信局域网：Mac 可以用网线，手机可以用 Wi-Fi。不支持跨互联网连接。',
                'On a shared trusted local network: Mac can use Ethernet and phone Wi-Fi. Internet-wide connections are not supported here.',
              ),
              style: theme.textTheme.bodySmall,
            ),
            if (_bindingAvailable) ...[
              const SizedBox(height: 14),
              FilledButton.tonalIcon(
                key: const ValueKey('remote-durable-binding'),
                onPressed: _busy ? null : _openDeviceBinding,
                icon: const Icon(Icons.verified_user_outlined),
                label: Text(tr('长期设备授权', 'Durable device authorization')),
              ),
            ],
            const SizedBox(height: 14),
            _connectionJourneys(),
            if (_notice.isNotEmpty) ...[
              const SizedBox(height: 6),
              Semantics(
                label: _restoreFeedback
                    ? tr('重连反馈', 'Reconnect feedback')
                    : tr('连接反馈', 'Connection feedback'),
                child: _connectionNotice(theme.textTheme, theme.colorScheme),
              ),
            ],
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 10),
                child: LinearProgressIndicator(),
              ),
            const SizedBox(height: 20),
            if (_newDevice)
              ..._pairJourney(theme)
            else
              ..._restoreJourney(temporary, theme),
          ],
        ),
      ),
    );
  }

  Widget _recovery() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text(
        tr('原请求记录', 'Original requests'),
        style: Theme.of(context).textTheme.titleLarge,
      ),
      const SizedBox(height: 8),
      Text(
        tr(
          '查询只读取主机记录，不执行请求。原请求未记录并且明确确认后，才能重试。',
          'Lookup is read-only. Retry requires not-recorded evidence and explicit confirmation.',
        ),
      ),
      const SizedBox(height: 12),
      for (final e in _pending)
        Card(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e.kind == RemoteOutboxKind.message
                      ? tr('发送消息', 'Message send')
                      : tr('审批决定', 'Approval decision'),
                ),
                Text(
                  tr('原目标：', 'Original target: ') + e.target,
                  key: ValueKey('remote-original-target-${e.requestId}'),
                  softWrap: true,
                ),
                if (e.kind == RemoteOutboxKind.decision) ...[
                  Text(
                    e.choice == 'approve'
                        ? tr('原选择：批准', 'Original choice: approve')
                        : tr('原选择：拒绝', 'Original choice: reject'),
                  ),
                  Text(
                    tr('原版本：', 'Original revision: ') + e.revision.toString(),
                    key: ValueKey('remote-original-revision-${e.requestId}'),
                  ),
                  Text(tr('原校验值（完整）：', 'Full original digest:')),
                  Text(
                    e.digest,
                    key: ValueKey('remote-original-digest-${e.requestId}'),
                    softWrap: true,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (_notRecorded.contains(e.requestId) &&
                      _retryAction(e) == null)
                    Text(
                      tr(
                        '当前原审批绑定、状态或效果次数尚未核实，只能查询。请返回原会话核对，不会重复或反向提交。',
                        'The original approval binding, state or effect count is unverified. Lookup only; return to the original conversation. No repeated or reverse decision.',
                      ),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
                Text(
                  _notRecorded.contains(e.requestId)
                      ? tr(
                          '尚未记录；需确认原内容',
                          'Not recorded; confirm original intent',
                        )
                      : tr('等待查询确认', 'Awaiting lookup'),
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    OutlinedButton(
                      key: ValueKey('remote-lookup-${e.requestId}'),
                      onPressed: _canRecover ? () => _recover(e) : null,
                      child: Text(tr('查询原请求', 'Look up original')),
                    ),
                    if (_notRecorded.contains(e.requestId))
                      FilledButton(
                        key: ValueKey('remote-retry-${e.requestId}'),
                        onPressed:
                            _canRecover &&
                                (e.kind == RemoteOutboxKind.message ||
                                    _retryAction(e) != null)
                            ? () => _retry(e)
                            : null,
                        child: Text(tr('重试原请求', 'Retry original')),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      if (_pending.isEmpty) Text(tr('暂无待确认记录。', 'No unconfirmed records.')),
      TextButton(
        onPressed: () => setState(() => _showRecovery = false),
        child: Text(tr('返回会话', 'Back to chat')),
      ),
    ],
  );
  Widget _workbench() {
    final snapshot = _snapshot!, wb = snapshot['workbench'] as Json;
    final unresolvedIds = _pending
        .where((e) => e.kind == RemoteOutboxKind.decision)
        .map((e) => e.target)
        .toSet();
    final orderedActions = remoteApprovalOrder(
      (wb['actions'] as List).cast<Json>(),
      unresolvedIds,
    );
    final displayWb = <String, dynamic>{...wb, 'actions': orderedActions};
    final groupHeads = <String>{};
    RemoteApprovalGroup? previousGroup;
    for (final action in orderedActions) {
      final group = remoteApprovalGroup(action, unresolvedIds);
      if (group != previousGroup) groupHeads.add(action['id'] as String);
      previousGroup = group;
    }
    final device = snapshot['device'] as Json;
    final actorId = device['id'] as String;
    final approvedName = device['name'] as String;
    // A host-approved label is not a verified hardware identity. Do not
    // render format/direction controls as an apparently different label.
    final displayName =
        RegExp(
          r'[\x00-\x1f\x7f-\x9f\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]',
        ).hasMatch(approvedName)
        ? tr('名称含不可显示字符', 'Name contains non-displayable characters')
        : approvedName;
    final authEnding = actorId.substring(actorId.length - 6);
    final record = _temporary;
    final live =
        _fresh &&
        record != null &&
        record.actorId == actorId &&
        record.scope == _session?.scope &&
        record.isLiveAt(_clock());
    final expiry = live
        ? DateTime.fromMillisecondsSinceEpoch(record.expiresAt).toLocal()
        : null;
    String pad(int n) => n.toString().padLeft(2, '0');
    final expiryLabel = expiry == null
        ? null
        : '${expiry.year}-${pad(expiry.month)}-${pad(expiry.day)} '
              '${pad(expiry.hour)}:${pad(expiry.minute)}:${pad(expiry.second)}';
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Tooltip(
                      message: live
                          ? tr(
                              'Mac 核准的授权名称：$displayName',
                              'Mac-authorized name: $displayName',
                            )
                          : tr(
                              '上次核验名称：$displayName',
                              'Last verified name: $displayName',
                            ),
                      child: Text(
                        live
                            ? displayName
                            : tr('上次：$displayName', 'Last: $displayName'),
                        key: const ValueKey('remote-approved-device-name'),
                        style: Theme.of(context).textTheme.labelMedium,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            '${tr('授权尾号', 'Auth ending')} …$authEnding',
                            key: const ValueKey('remote-auth-ending'),
                            style: Theme.of(context).textTheme.labelSmall,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Tooltip(
                          key: const ValueKey('remote-auth-expiry'),
                          triggerMode: TooltipTriggerMode.tap,
                          message: expiryLabel == null
                              ? tr(
                                  '当前授权待核实',
                                  'Current authorization unverified',
                                )
                              : tr(
                                  '到期于 $expiryLabel（本地时间）',
                                  'Expires $expiryLabel (local time)',
                                ),
                          child: const Icon(Icons.info_outline, size: 14),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              TextButton(
                key: const ValueKey('remote-disconnect'),
                onPressed: () => _disconnect(),
                child: Text(tr('断开连接', 'Disconnect')),
              ),
            ],
          ),
        ),
        if (!_storageReady || _pending.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    !_storageReady
                        ? tr(
                            '恢复记录未核实，暂时只读',
                            'Recovery records unverified; read-only',
                          )
                        : tr(
                            '${_pending.length} 条原请求待确认',
                            '${_pending.length} unconfirmed requests',
                          ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('remote-recovery'),
                  onPressed: _storageReady
                      ? () => setState(() => _showRecovery = true)
                      : (_busy ? null : _refresh),
                  child: Text(
                    _storageReady ? tr('查看', 'Review') : tr('刷新', 'Refresh'),
                  ),
                ),
              ],
            ),
          ),
        if (_notice.isNotEmpty && _showRecovery)
          Padding(padding: const EdgeInsets.all(8), child: Text(_notice)),
        Expanded(
          child: _showRecovery
              ? _recovery()
              : AxisWorkbench(
                  key: ValueKey('remote-workbench-$_workbenchGeneration'),
                  data: displayWb,
                  english: widget.english,
                  fresh: _fresh,
                  busy: _busy,
                  admin: false,
                  mutationsAllowed: _storageReady && _pending.isEmpty,
                  showDeveloperTools: false,
                  deviceName: (snapshot['device'] as Json)['name'] as String,
                  host: _session!.scope.endpoint,
                  sequence: snapshot['sequence'] as int,
                  notice: _notice,
                  noticeIsInformational: _informational,
                  unconfirmedDecisionIds: unresolvedIds,
                  historyScope: (
                    session: _session,
                    scope: _session?.scope,
                    actor: _session?.actorId,
                    epoch: _epoch,
                  ),
                  onLoadOlder: _session!.historySupported
                      ? _loadOlderHistory
                      : null,
                  onSelect: (id) => _refresh(selection: id),
                  onRefresh: _refresh,
                  onPreferences: widget.onPreferences,
                  onDeveloper: () {},
                  onCreateProject: (_, _) async =>
                      const MutationOutcome.rejected(),
                  onCreateSession: (_, _, _) async =>
                      const MutationOutcome.rejected(),
                  onRequestApproval: (_, _) async =>
                      const MutationOutcome.rejected(),
                  onSend: _send,
                  approvalTile: (a) => _approval(
                    a,
                    groupStart: groupHeads.contains(a['id']),
                    group: remoteApprovalGroup(a, unresolvedIds),
                  ),
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: _connected
          ? _workbench()
          : Column(
              children: [
                if (widget.onPreferences != null)
                  Align(
                    alignment: Alignment.centerRight,
                    child: IconButton(
                      tooltip: tr('设置', 'Settings'),
                      icon: const Icon(Icons.settings_outlined),
                      onPressed: widget.onPreferences,
                    ),
                  ),
                Expanded(child: _connection()),
              ],
            ),
    ),
  );
}

// Passive plain text throughout. No Markdown, external links/images or
// clipboard side effects. Every valid exact technical field is fully visible.
class _RemoteApprovalEvidence extends StatelessWidget {
  const _RemoteApprovalEvidence({
    required this.presentation,
    this.choice,
    this.originalChoice = false,
  });
  final RemoteApprovalPresentation presentation;
  final String? choice;
  final bool originalChoice;

  @override
  Widget build(BuildContext context) {
    final p = presentation;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final type = theme.textTheme;
    Widget field(String name, String value, String key) => Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            name,
            style: type.labelMedium?.copyWith(color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            key: ValueKey('remote-evidence-$key'),
            softWrap: true,
            style: type.bodySmall,
          ),
        ],
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(p.tr('实际操作范围', 'Actual operation scope'), style: type.titleSmall),
        const SizedBox(height: 6),
        Text(p.operationScope),
        if (choice != null) ...[
          const SizedBox(height: 8),
          Text(
            (originalChoice ? p.tr('原选择：', 'Original choice: ') : '') +
                p.effectOfChoice(choice!),
            style: type.titleSmall,
          ),
        ] else ...[
          const SizedBox(height: 8),
          Text(p.resultSummary),
          Text(
            p.tr('打开时的记录；不额外读取主机。', 'Record at opening; no extra host read.'),
            style: type.bodySmall,
          ),
        ],
        const Divider(height: 24),
        Text(p.tr('主机提供的原始文字', 'Original host text'), style: type.titleSmall),
        Text(
          p.tr(
            r'原文仅供阅读；不可见控制字符以 \uXXXX 显示，不作为操作指令。',
            r'Host text is read-only. Invisible controls appear as \uXXXX; never treated as instructions.',
          ),
          style: type.bodySmall?.copyWith(color: colors.onSurfaceVariant),
        ),
        field(p.tr('主机原始标题', 'Original host title'), p.rawTitle, 'title'),
        field(
          p.tr('主机原始描述', 'Original host description'),
          p.rawDescription,
          'description',
        ),
        if (!p.fullTextReviewable)
          Text(
            p.tr(
              '原文缺失、格式无效或超过审查上限，以上仅为有界预览；不能提交决定。',
              'Original text is missing, malformed or exceeds the review limit; this is a bounded preview only. No decision allowed.',
            ),
            style: type.bodySmall?.copyWith(color: colors.error),
          ),
        const Divider(height: 24),
        Text(
          p.tr('精确授权绑定', 'Exact authorization binding'),
          style: type.titleSmall,
        ),
        field(p.tr('操作类型', 'Operation kind'), p.rawKind, 'kind'),
        field(p.tr('请求目标（ID）', 'Action target (ID)'), p.rawTarget, 'target'),
        field(p.tr('会话（ID）', 'Conversation (ID)'), p.rawSession, 'session'),
        field(p.tr('版本', 'Revision'), p.rawRevision, 'revision'),
        field(p.tr('校验值（完整 Digest）', 'Full digest'), p.rawDigest, 'digest'),
        field(
          p.tr('主机记录的效果次数', 'Host-recorded effect count'),
          p.countLabel,
          'count',
        ),
        field(p.tr('创建时间', 'Created'), p.createdLabel, 'created'),
        if (!p.pending)
          field(p.tr('处理时间', 'Decided'), p.decidedLabel, 'decided'),
        if (!p.bindingReviewable)
          Text(
            p.tr(
              '绑定证据未通过核验；不可提交新决定。',
              'Binding evidence is unverified; no new decision.',
            ),
            style: type.bodySmall?.copyWith(color: colors.error),
          ),
      ],
    );
  }
}

class _OriginalRetryDialog extends StatefulWidget {
  const _OriginalRetryDialog({
    required this.entry,
    required this.english,
    this.action,
  });
  final RemoteOutboxEntry entry;
  final bool english;
  final Json? action;
  @override
  State<_OriginalRetryDialog> createState() => _OriginalRetryDialogState();
}

class _OriginalRetryDialogState extends State<_OriginalRetryDialog> {
  final _controller = TextEditingController();
  String tr(String zh, String en) => widget.english ? en : zh;
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry,
        message = widget.entry.kind == RemoteOutboxKind.message;
    bool matches = !message && widget.action != null;
    if (message) {
      try {
        matches =
            remoteMessageDigest(normalizeRemoteMessage(_controller.text)) ==
            entry.digest;
      } catch (_) {}
    }
    return AlertDialog(
      title: Text(tr('重试原请求', 'Retry original request')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (message) ...[
              Text(
                tr(
                  '本机没有保存消息原文。请输入完全相同的原消息。',
                  'Original text was not stored. Re-enter the exact original message.',
                ),
              ),
              TextField(
                key: const ValueKey('remote-retry-message'),
                controller: _controller,
                maxLines: 3,
                maxLength: 2000,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: tr('原消息', 'Original message'),
                ),
              ),
            ] else ...[
              if (widget.action case final action?)
                _RemoteApprovalEvidence(
                  presentation: RemoteApprovalPresentation(
                    record: action,
                    selectedSession: action['sessionId'] as String?,
                    fresh: true,
                    unconfirmed: true,
                    storageReady: true,
                    canWrite: false,
                    english: widget.english,
                  ),
                  choice: entry.choice,
                  originalChoice: true,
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
          key: const ValueKey('remote-confirm-retry'),
          onPressed: matches
              ? () => Navigator.pop(context, (
                  confirm: true,
                  text: message ? _controller.text : null,
                ))
              : null,
          child: Text(tr('重试原请求', 'Retry original')),
        ),
      ],
    );
  }
}
