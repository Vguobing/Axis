import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';

import 'axis_api.dart';
import 'axis_theme.dart';
import 'mutation_recovery.dart';
import 'preferences.dart';
import 'workbench.dart';

void main() => runApp(const AxisApp());
typedef ApiFactory = AxisApi Function(String);
typedef CredentialProvider = Future<String?> Function(bool pairing);

class AxisApp extends StatefulWidget {
  const AxisApp({
    super.key,
    this.apiFactory = AxisApi.new,
    this.useNativeCredential,
    this.credentialProvider,
    this.initialAddress = const String.fromEnvironment(
      'AXIS_LOCAL_ENDPOINT',
      defaultValue: 'http://127.0.0.1:8788',
    ),
    this.requireManagedHostProof = true,
    this.autoLaunchLocalHost = true,
  });
  final String initialAddress;
  final bool requireManagedHostProof, autoLaunchLocalHost;
  final bool? useNativeCredential;
  final CredentialProvider? credentialProvider;
  final ApiFactory apiFactory;
  @override
  State<AxisApp> createState() => _AxisAppState();
}

class _AxisAppState extends State<AxisApp> {
  bool english = false;
  ThemeMode mode = ThemeMode.dark;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '天枢 Axis',
    debugShowCheckedModeBanner: false,
    theme: AxisTheme.create(Brightness.light),
    darkTheme: AxisTheme.create(Brightness.dark),
    themeMode: mode,
    home: AxisHome(
      english: english,
      mode: mode,
      onTheme: (value) => setState(() => mode = value),
      onLanguage: () => setState(() => english = !english),
      apiFactory: widget.apiFactory,
      useNativeCredential: widget.useNativeCredential ?? Platform.isMacOS,
      credentialProvider: widget.credentialProvider,
      initialAddress: widget.initialAddress,
      requireManagedHostProof: widget.requireManagedHostProof,
      autoLaunchLocalHost: widget.autoLaunchLocalHost,
    ),
  );
}

class AxisHome extends StatefulWidget {
  const AxisHome({
    super.key,
    required this.english,
    required this.onLanguage,
    required this.mode,
    required this.onTheme,
    required this.apiFactory,
    required this.useNativeCredential,
    this.credentialProvider,
    required this.initialAddress,
    required this.requireManagedHostProof,
    required this.autoLaunchLocalHost,
  });
  final String initialAddress;
  final bool requireManagedHostProof, autoLaunchLocalHost;
  final bool useNativeCredential;
  final CredentialProvider? credentialProvider;
  final bool english;
  final VoidCallback onLanguage;
  final ThemeMode mode;
  final ValueChanged<ThemeMode> onTheme;
  final ApiFactory apiFactory;
  @override
  State<AxisHome> createState() => _AxisHomeState();
}

class _OpenPreferencesIntent extends Intent {
  const _OpenPreferencesIntent();
}

class _AxisHomeState extends State<AxisHome> {
  late final address = TextEditingController(text: widget.initialAddress);
  final credential = TextEditingController(),
      name = TextEditingController(text: 'Axis device');
  final connectFocus = FocusNode(debugLabel: 'connect action');
  bool pairing = false, busy = false, fresh = false, developer = false;
  String? selectedSessionId;
  AxisApi? api;
  Json? snapshot;
  List<Json> devices = [];
  final Map<
    String,
    ({Json action, String choice, String id, bool wasUncertain})
  >
  pending = {};
  String message = '';
  String? invitation;
  int? expiry;
  Timer? timer;
  bool backgroundSync = false, preferencesOpen = false;
  int syncGeneration = 0;
  static const preferencesChannel = MethodChannel('axis/preferences');
  static const localHostChannel = MethodChannel('axis/local-host');
  static const credentialChannel = MethodChannel('axis/credential');
  bool rememberedCredential = false;
  bool recoverySupported = false;
  bool get nativeRemember =>
      Platform.isMacOS &&
      widget.useNativeCredential &&
      widget.credentialProvider == null &&
      widget.requireManagedHostProof;

  Future<void> updateRememberedStatus() async {
    if (!nativeRemember) return;
    bool saved = false;
    try {
      saved =
          await credentialChannel.invokeMethod<bool>('rememberedStatus') ??
          false;
    } catch (_) {
      /* Older native plugin: continue with manual login. */
    }
    if (mounted) setState(() => rememberedCredential = saved);
  }

  Future<void> forgetRememberedCredential() async {
    if (!nativeRemember || busy) return;
    try {
      final forgotten = await credentialChannel.invokeMethod<bool>(
        'forgetRemembered',
      );
      await updateRememberedStatus();
      if (mounted) {
        setState(
          () => message = forgotten == true
              ? tr(
                  '已取消记住令牌文件；下次连接需重新授权。',
                  'Forgot remembered token file; authorize again next time.',
                )
              : tr(
                  '无法移除本地授权，请重试。',
                  'Could not remove local authorization. Retry.',
                ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => message = tr(
            '无法移除本地授权。',
            'Could not remove local authorization.',
          ),
        );
      }
    }
  }

  String localHostState = 'idle';
  bool launchBusy = false;

  Future<void> launchLocalHost() async {
    if (!Platform.isMacOS ||
        !widget.useNativeCredential ||
        !widget.autoLaunchLocalHost ||
        launchBusy ||
        (api != null && fresh)) {
      return;
    }
    setState(() {
      launchBusy = true;
      localHostState = 'requesting';
    });
    try {
      final result = await localHostChannel.invokeMapMethod<String, dynamic>(
        'launch',
      );
      if (mounted) {
        setState(
          () => localHostState = result?['state']?.toString() ?? 'unavailable',
        );
      }
    } on MissingPluginException {
      if (mounted) setState(() => localHostState = 'unavailable');
    } catch (_) {
      if (mounted) setState(() => localHostState = 'launch_failed');
    } finally {
      if (mounted) setState(() => launchBusy = false);
    }
  }

  String get hostLaunchHint => switch (localHostState) {
    'requesting' => tr('正在请求启动本地主机…', 'Requesting local host startup…'),
    'requested' => tr(
      '已请求启动本地主机。连接时将先核验其身份；不会自动发送令牌。',
      'Local host startup requested. The identity will be checked before sending credentials.',
    ),
    'launch_failed' || 'invalid_helper' => tr(
      '本机启动器不可用。请按项目指南重新安装。',
      'Local launcher unavailable. Reinstall using the project guide.',
    ),
    _ => tr(
      '开发版本可通过项目启动脚本启动主机。本地令牌不是 API Key。',
      'Development builds can start the host using the project script. The local token is not an API key.',
    ),
  };

  Future<void> openPreferences() async {
    if (!mounted ||
        preferencesOpen ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    preferencesOpen = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => AxisPreferences(
          english: widget.english,
          mode: widget.mode,
          onLanguage: widget.onLanguage,
          onTheme: widget.onTheme,
          isMac: Platform.isMacOS,
        ),
      );
    } finally {
      preferencesOpen = false;
    }
  }

  String tr(String zh, String en) => widget.english ? en : zh;
  bool get admin => snapshot?['device']?['role'] == 'admin';
  List<Json> get actions => (snapshot?['actions'] as List? ?? []).cast<Json>();
  List<Json> get events => (snapshot?['events'] as List? ?? []).cast<Json>();
  Json? get workbench => snapshot?['workbench'] as Json?;
  List<Json> get developerActions {
    final ids = ((workbench?['sessions'] as List?) ?? [])
        .cast<Json>()
        .map((s) => s['id'])
        .toSet();
    return actions.where((a) => !ids.contains(a['sessionId'])).toList();
  }

  @override
  void initState() {
    super.initState();
    if (Platform.isMacOS) {
      preferencesChannel.setMethodCallHandler((call) async {
        if (call.method == 'open') unawaited(openPreferences());
      });
    }
    if (nativeRemember) unawaited(updateRememberedStatus());
    if (widget.autoLaunchLocalHost &&
        widget.useNativeCredential &&
        Platform.isMacOS) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(launchLocalHost());
      });
    }
    timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted) return;
      if (expiry != null && DateTime.now().millisecondsSinceEpoch >= expiry!) {
        setState(() {
          invitation = null;
          expiry = null;
        });
      }
      if (api != null && !busy && !backgroundSync) unawaited(poll());
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    if (Platform.isMacOS) preferencesChannel.setMethodCallHandler(null);
    api?.close();
    address.dispose();
    credential.dispose();
    name.dispose();
    connectFocus.dispose();
    super.dispose();
  }

  Future<void> guarded(Future<void> Function() task) async {
    if (busy) return;
    syncGeneration++; // Reject any in-flight background snapshot before a foreground action.
    setState(() => busy = true);
    try {
      await task();
    } catch (e) {
      if (mounted) {
        setState(() {
          fresh = false;
          message = e is AxisApiError
              ? (e.code == 'unverified_host'
                    ? tr(
                        '主机身份未通过验证。没有发送令牌，请启动新版天枢主机后重试。',
                        'Host identity could not be verified. No token was sent. Start the updated host and retry.',
                      )
                    : e.message)
              : tr(
                  '连接或请求失败，状态未知。请重新同步，不要盲目重试。',
                  'Request failed; state unknown. Refresh before retrying.',
                );
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  // Polling is read-only and must not disable foreground controls. A snapshot
  // that started before navigation/mutation, disconnect, or another host may
  // never overwrite the foreground state. Device details refresh explicitly.
  Future<void> poll() async {
    final target = api;
    if (target == null || busy || backgroundSync) return;
    backgroundSync = true;
    final generation = syncGeneration;
    final session = selectedSessionId;
    bool current() =>
        mounted &&
        api == target &&
        generation == syncGeneration &&
        !busy &&
        selectedSessionId == session;
    try {
      final next = await target.stateFor(session);
      if (!current()) return;
      final resolved = await reconcileDecisions(target, next, current);
      if (!current()) return;
      applySnapshot(next, clearNotice: !fresh);
      applyDecisionReconciliation(resolved);
    } catch (_) {
      if (mounted && api == target && generation == syncGeneration && !busy) {
        setState(() {
          fresh = false;
          message = tr(
            '连接暂时中断，请检查主机并刷新。',
            'Connection interrupted; check the host and refresh.',
          );
        });
      }
    } finally {
      backgroundSync = false;
    }
  }

  Future<Map<String, String>> reconcileDecisions(
    AxisApi target,
    Json next,
    bool Function() current,
  ) async {
    final resolved = <String, String>{};
    if (!current() || !recoverySupported || pending.isEmpty) return resolved;
    final visible = [
      ...((next['actions'] as List?) ?? []).cast<Json>(),
      ...((next['workbench']?['actions'] as List?) ?? []).cast<Json>(),
    ];
    final outstanding = Map.of(pending);
    for (final entry in outstanding.entries) {
      if (!current()) return {};
      final request = entry.value;
      try {
        final receipt = await target.decisionReceipt(
          request.action,
          request.choice,
          request.id,
        );
        if (!current()) return {};
        if (pending[entry.key]?.id != request.id) continue;
        if (receipt != null &&
            decisionMatches(receipt, request.action, request.choice) &&
            !visible.any(
              (a) => a['id'] == entry.key && a['status'] == 'pending',
            )) {
          // If the snapshot preceded this commit, keep the original key locked
          // until a subsequent terminal snapshot can replace the stale card.
          resolved[entry.key] = 'committed';
        } else if (receipt == null &&
            visible.any(
              (a) =>
                  a['id'] == entry.key &&
                  a['revision'] == request.action['revision'] &&
                  a['digest'] == request.action['digest'] &&
                  ['succeeded', 'rejected'].contains(a['status']),
            )) {
          // The snapshot preceded the lookup. The exact action is terminal,
          // but this particular decision key has no receipt. Never claim
          // this actor's request was the successful one; no retry needed.
          resolved[entry.key] = 'terminal_other';
        }
      } catch (_) {
        /* Retain the original request; no automatic resend. */
      }
    }
    return resolved;
  }

  bool decisionMatches(Json receipt, Json action, String choice) =>
      receipt['id'] == action['id'] &&
      receipt['revision'] == action['revision'] &&
      receipt['digest'] == action['digest'] &&
      receipt['status'] == (choice == 'approve' ? 'succeeded' : 'rejected') &&
      receipt['effectCount'] == (choice == 'approve' ? 1 : 0);

  void applyDecisionReconciliation(Map<String, String> resolved) {
    if (resolved.isEmpty || !mounted) return;
    setState(() {
      for (final id in resolved.keys) {
        pending.remove(id);
      }
      message = resolved.containsValue('terminal_other')
          ? tr(
              '主机动作已有终态；本次决定的原请求未获确认，以主机记录为准。',
              'The action is terminal; this exact decision request was not confirmed. See host journal.',
            )
          : tr(
              '已从主机记录核实原审批结果。',
              'Recovered original approval result from the host.',
            );
    });
  }

  Future<void> sync(AxisApi target) async {
    final next = await target.stateFor(selectedSessionId);
    final nextDevices = next['device']?['role'] == 'admin'
        ? (await target.devices())['devices'] as List
        : const [];
    bool current() => mounted && api == target;
    if (!current()) return;
    final resolved = await reconcileDecisions(target, next, current);
    if (!current()) return;
    applySnapshot(next, nextDevices: nextDevices.cast<Json>());
    applyDecisionReconciliation(resolved);
  }

  void applySnapshot(
    Json next, {
    List<Json>? nextDevices,
    bool clearNotice = true,
  }) {
    setState(() {
      snapshot = next;
      selectedSessionId = next['workbench']?['selectedSessionId'] as String?;
      if (nextDevices != null) devices = nextDevices;
      if (next['device']?['role'] != 'admin') devices = [];
      fresh = true;
      for (final a in [
        ...actions,
        ...((workbench?['actions'] as List?) ?? []).cast<Json>(),
      ]) {
        if (!recoverySupported && a['status'] != 'pending') {
          pending.remove(a['id']);
        }
      }
      if (clearNotice) message = '';
    });
  }

  Future<void> refresh() => guarded(() async {
    final a = api;
    if (a != null) await sync(a);
  });
  Future<void> connect() async {
    if (busy || api != null) return;
    final endpoint = address.text, deviceName = name.text;
    final usePairing = pairing;
    // Keep the connection input semantics stable on macOS; move focus
    // to the persistent Connect button before starting network work.
    connectFocus.requestFocus();
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || busy) return;
    await guarded(() async {
      final target = widget.apiFactory(endpoint);
      bool nativeCommit = false;
      try {
        // Do not ask the person for a secret when the local service is absent.
        final health = await target.health();
        if (health['protocol'] != 1 || health['mode'] != 'local-demo-marker') {
          throw const FormatException('Wrong protocol');
        }
        if (!usePairing &&
            widget.requireManagedHostProof &&
            !(health['capabilities'] as List? ?? []).contains(
              'host-proof-v1',
            )) {
          throw const AxisApiError(
            409,
            'unverified_host',
            'Managed host proof required.',
          );
        }
        if (!mounted) {
          target.close();
          return;
        }
        String? input;
        if (widget.useNativeCredential) {
          final provider = widget.credentialProvider;
          if (provider != null) {
            input = await provider(usePairing);
          } else {
            final options = {
              'pairing': usePairing,
              'english': widget.english,
              'managed': widget.requireManagedHostProof,
              'endpoint': target.base.toString(),
            };
            // Only after the user explicitly presses Connect and health is
            // compatible. The native side checks its sealed runtime path.
            if (nativeRemember && !usePairing && rememberedCredential) {
              try {
                input = await credentialChannel.invokeMethod<String>(
                  'restoreRemembered',
                  options,
                );
              } catch (_) {
                /* fall back to an explicit prompt */
              }
              await updateRememberedStatus();
            }
            input ??= await credentialChannel.invokeMethod<String>(
              'prompt',
              options,
            );
          }
        } else {
          input = credential.text;
        }
        if (input == null || input.trim().isEmpty || !mounted) {
          target.close();
          return;
        }
        if (usePairing) {
          await target.pair(input, deviceName);
        } else {
          // For installed normal apps, public health is not a trust signal.
          if (widget.requireManagedHostProof) {
            await target.verifyAdminHost(input, health);
          }
          target.setToken(input);
        }
        api?.close();
        api = target;
        recoverySupported = (health['capabilities'] as List? ?? []).contains(
          'request-recovery-v1',
        );
        selectedSessionId = null;
        pending.clear();
        await sync(target);
        if (nativeRemember && !usePairing) {
          // Persistence is optional and cannot turn a successful login into a
          // failure. Commit only after authenticated state has been obtained.
          try {
            nativeCommit =
                await credentialChannel.invokeMethod<bool>(
                  'commitRemembered',
                ) ==
                true;
            await updateRememberedStatus();
            if (!nativeCommit && mounted) {
              setState(
                () => message = tr(
                  '已连接；未能保存本机文件授权，下次仍需选择。',
                  'Connected; local file authorization was not saved. Select it again next time.',
                ),
              );
            }
          } on MissingPluginException {
            /* legacy native build */
          } catch (_) {
            if (mounted) {
              setState(
                () => message = tr(
                  '已连接；记住令牌文件未成功。',
                  'Connected; could not remember the token file.',
                ),
              );
            }
          }
        }
      } catch (_) {
        target.close();
        if (api == target) {
          api = null;
          snapshot = null;
          devices = [];
          recoverySupported = false;
        }
        rethrow;
      } finally {
        if (nativeRemember && !nativeCommit) {
          try {
            await credentialChannel.invokeMethod<void>('discardRemembered');
          } catch (_) {}
        }
      }
    });
  }

  void disconnect() {
    syncGeneration++;
    api?.close();
    setState(() {
      api = null;
      snapshot = null;
      selectedSessionId = null;
      developer = false;
      devices = [];
      fresh = false;
      recoverySupported = false;
      pending.clear();
      invitation = null;
      expiry = null;
      message = '';
    });
  }

  Future<void> perform(Json action, String choice) async {
    final id = action['id'] as String;
    if (!fresh || busy || api == null || action['status'] != 'pending') return;
    final already = pending[id];
    if (already == null) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            choice == 'approve'
                ? tr('确认批准', 'Confirm approval')
                : tr('确认拒绝', 'Confirm rejection'),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title(action)),
                const SizedBox(height: 8),
                Text(
                  tr(
                    '仅为无害 SQLite 标记；不会运行命令或 AI。',
                    'Harmless SQLite marker only; no command or AI.',
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'ID: ${action['id']}\nRevision: ${action['revision']}\nDigest: ${action['digest']}',
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('取消', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('确认', 'Confirm')),
            ),
          ],
        ),
      );
      if (ok != true || !mounted || !fresh || busy || api == null) return;
      // Retain exact binding and retry key. Never reinterpret a lost response.
      pending[id] = (
        action: Map<String, dynamic>.from(action),
        choice: choice,
        id: newDecisionId(),
        wasUncertain: false,
      );
    } else if (already.choice != choice) {
      return;
    }
    bool decisionConfirmed = false;
    await guarded(() async {
      final target = api!;
      final req = pending[id]!;
      try {
        final stored = recoverySupported
            ? await target.decisionReceipt(req.action, req.choice, req.id)
            : null;
        final result =
            stored ?? await target.decide(req.action, req.choice, req.id);
        if (!mounted || api != target) return;
        if (!decisionMatches(result, req.action, req.choice)) {
          throw const FormatException('Unexpected decision response');
        }
        decisionConfirmed = true;
        // Keep exact binding until a fresh terminal card/receipt reconciles.
        if (!recoverySupported) pending.remove(id);
        await sync(target);
        if (mounted) {
          setState(
            () =>
                message = tr('主机已确认结果；以记录为准。', 'Host confirmed; see journal.'),
          );
        }
      } catch (error) {
        if (pending.containsKey(id)) {
          if (!req.wasUncertain &&
              !decisionConfirmed &&
              error is AxisApiError &&
              definiteRejection(error)) {
            pending.remove(id);
          } else {
            pending[id] = (
              action: req.action,
              choice: req.choice,
              id: req.id,
              wasUncertain: true,
            );
          }
        }
        rethrow;
      }
    });
    if (decisionConfirmed && !fresh && mounted) {
      setState(
        () => message = tr(
          '主机已确认审批；刷新状态失败，请先重新同步。',
          'Host confirmed the decision; refresh failed. Synchronize before continuing.',
        ),
      );
    }
  }

  void selectSession(String id) {
    if (!fresh || busy || api == null) return;
    selectedSessionId = id;
    unawaited(refresh());
  }

  // Only well-defined server faults before mutation can be a definite
  // rejection of THIS attempt. A prior unknown stays unknown in the UI.
  bool definiteRejection(AxisApiError error) =>
      (error.status == 400 &&
          [
            'invalid_field',
            'invalid_request_id',
            'invalid_decision',
            'bad_json',
          ].contains(error.code)) ||
      (error.status == 401 && error.code == 'unauthorized') ||
      (error.status == 403 && error.code == 'forbidden') ||
      (error.status == 404 &&
          ['project_not_found', 'session_not_found'].contains(error.code)) ||
      (error.status == 409 && error.code == 'capacity');

  Future<MutationOutcome<T>> workspaceMutation<T>({
    required String kind,
    required String targetId,
    required String payload,
    required String key,
    required Future<Json> Function(AxisApi) submit,
    required T Function(Json) confirmed,
  }) async {
    MutationOutcome<T> outcome = const MutationOutcome.unknown();
    if (busy || !fresh || api == null) return outcome;
    var receiptConfirmed = false;
    await guarded(() async {
      final target = api!;
      // An authoritative lookup does not mutate. On retry after a lost reply,
      // use the stored result rather than another write if it exists.
      Json result;
      try {
        final stored = recoverySupported
            ? await target.workspaceReceipt(kind, targetId, payload, key)
            : null;
        result = stored ?? await submit(target);
      } on AxisApiError catch (error) {
        if (definiteRejection(error)) {
          outcome = const MutationOutcome.rejected();
        }
        rethrow;
      }
      if (!mounted || api != target) return;
      final value = confirmed(result);
      outcome = MutationOutcome.confirmed(value);
      receiptConfirmed = true;
      await sync(target);
    });
    if (receiptConfirmed && !fresh && mounted) {
      setState(
        () => message = tr(
          '主机已确认提交；刷新状态失败，请先重新同步。',
          'Host confirmed the commit; refresh failed. Synchronize before continuing.',
        ),
      );
    }
    return outcome;
  }

  String receiptId(Object? value) {
    if (value is! String || !RegExp(r'^[a-zA-Z0-9-]{1,128}$').hasMatch(value)) {
      throw const FormatException('Invalid result identifier');
    }
    return value;
  }

  Future<MutationOutcome<String>> createProject(String name, String key) =>
      workspaceMutation(
        kind: 'project',
        targetId: '',
        payload: name,
        key: key,
        submit: (a) => a.createProject(name, key),
        confirmed: (r) => receiptId(r['projectId']),
      );

  Future<MutationOutcome<String>> createSession(
    String project,
    String title,
    String key,
  ) => workspaceMutation(
    kind: 'session',
    targetId: project,
    payload: title,
    key: key,
    submit: (a) => a.createSession(project, title, key),
    confirmed: (r) {
      final value = receiptId(r['sessionId']);
      selectedSessionId = value;
      return value;
    },
  );

  Future<MutationOutcome<bool>> sendWorkspaceMessage(
    String session,
    String body,
    String key,
  ) => workspaceMutation(
    kind: 'message',
    targetId: session,
    payload: body,
    key: key,
    submit: (a) => a.sendMessage(session, body, key),
    confirmed: (r) {
      if (r['sessionId'] != session) {
        throw const FormatException('Invalid message receipt');
      }
      receiptId(r['messageId']);
      receiptId(r['replyId']);
      selectedSessionId = session;
      return true;
    },
  );

  Future<MutationOutcome<bool>> createWorkspaceApproval(
    String session,
    String key,
  ) => workspaceMutation(
    kind: 'demo_approval',
    targetId: session,
    payload: 'demo_marker',
    key: key,
    submit: (a) => a.requestDemoApproval(session, key),
    confirmed: (r) {
      if (r['sessionId'] != session) {
        throw const FormatException('Invalid approval receipt');
      }
      receiptId(r['actionId']);
      selectedSessionId = session;
      return true;
    },
  );

  Future<void> createDemo() => guarded(() async {
    final a = api!;
    await a.createDemo();
    await sync(a);
  });
  Future<void> createInvite() => guarded(() async {
    final r = await api!.createPairCode();
    if (mounted) {
      setState(() {
        invitation = r['code'] as String;
        expiry = r['expiresAt'] as int;
      });
    }
  });
  Future<void> revokeDevice(Json device) => guarded(() async {
    final a = api!;
    await a.revoke(device['id'] as String);
    await sync(a);
  });
  String status(String s) => switch (s) {
    'pending' => tr('待审批', 'Pending'),
    'rejected' => tr('已拒绝', 'Rejected'),
    'succeeded' => tr('已执行标记', 'Marker committed'),
    _ => s,
  };
  String title(Json a) => a['title'] == '保存演练标记'
      ? tr('保存演练标记', 'Save demo marker')
      : tr(
          '演练标记 ${a['title'].toString().split(' ').last}',
          a['title'].toString(),
        );
  Widget section(String title, String sub) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleLarge),
        Text(sub, style: Theme.of(context).textTheme.bodySmall),
      ],
    ),
  );
  Widget panel(Widget child) => Card(
    child: Padding(padding: const EdgeInsets.all(16), child: child),
  );
  Widget connectPanel() => panel(
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        section(
          tr('连接主机', 'Connect host'),
          tr('连接这台 Mac 的本地演练服务。', 'Connect to the demo host on this Mac.'),
        ),
        TextField(
          controller: address,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: tr('主机地址', 'Host address'),
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        SwitchListTile(
          value: pairing,
          onChanged: busy || api != null
              ? null
              : (v) => setState(() {
                  pairing = v;
                  credential.clear();
                }),
          title: Text(tr('使用一次性配对码', 'Use one-time pairing code')),
        ),
        if (pairing) ...[
          TextField(
            controller: name,
            decoration: InputDecoration(
              labelText: tr('设备名称', 'Device name'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (widget.useNativeCredential)
          Text(
            tr(
              '点击连接后，由 macOS 原生安全输入框接收令牌或配对码。',
              'Connect opens a native macOS secure credential prompt.',
            ),
          )
        else
          TextField(
            controller: credential,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: pairing
                  ? tr('配对码', 'Pairing code')
                  : tr('本机管理员令牌', 'Local admin token'),
              border: const OutlineInputBorder(),
            ),
          ),
        const SizedBox(height: 12),
        FilledButton.icon(
          focusNode: connectFocus,
          onPressed: busy || api != null ? null : () => unawaited(connect()),
          icon: const Icon(Icons.link),
          label: Text(
            api != null
                ? tr('已连接', 'Connected')
                : busy
                ? tr('连接中', 'Connecting')
                : tr('连接', 'Connect'),
          ),
        ),
        if (nativeRemember && rememberedCredential)
          TextButton.icon(
            onPressed: busy ? null : forgetRememberedCredential,
            icon: const Icon(Icons.lock_outline),
            label: Text(tr('取消记住本机令牌文件', 'Forget local token file')),
          ),
        Text(
          nativeRemember
              ? tr(
                  '令牌本身仅保留于内存；您可在选定本机文件时自愿允许以后只读访问。',
                  'The token stays in memory; you may explicitly remember read-only access to the selected local file.',
                )
              : tr(
                  '令牌仅在运行期间保留，不写入客户端文件。',
                  'Token remains in memory only; no client file storage.',
                ),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    ),
  );
  Widget statePanel() => panel(
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        section(
          tr('主机状态', 'Host state'),
          tr('服务端记录是唯一事实来源。', 'Host journal is authoritative.'),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Chip(
              label: Text(
                fresh
                    ? tr('已同步', 'Synchronized')
                    : tr('状态未知 / 已过期', 'Stale / unknown'),
              ),
              avatar: Icon(
                fresh ? Icons.check_circle : Icons.warning_amber,
                size: 18,
              ),
            ),
            Chip(
              label: Text(
                '${snapshot?['device']?['name'] ?? ''} · ${admin ? tr('管理员', 'Admin') : tr('审批设备', 'Approver')}',
              ),
            ),
            Chip(
              label: Text(
                '${tr('记录序号', 'Sequence')} ${snapshot?['sequence'] ?? '-'}',
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: busy ? null : refresh,
              icon: const Icon(Icons.refresh),
              label: Text(tr('同步', 'Refresh')),
            ),
            OutlinedButton(
              onPressed: busy ? null : disconnect,
              child: Text(tr('断开', 'Disconnect')),
            ),
            if (admin)
              FilledButton.icon(
                onPressed: busy || !fresh ? null : createDemo,
                icon: const Icon(Icons.add),
                label: Text(tr('创建演练 A/B', 'Create demo A/B')),
              ),
            if (admin &&
                widget.autoLaunchLocalHost &&
                localHostState == 'requested' &&
                api?.base.toString() == widget.initialAddress)
              OutlinedButton.icon(
                onPressed: busy
                    ? null
                    : () async {
                        try {
                          await localHostChannel
                              .invokeMapMethod<String, dynamic>('stop');
                        } catch (_) {
                          if (mounted) {
                            setState(
                              () => message = tr(
                                '无法打开停止主机确认。',
                                'Could not open host stop confirmation.',
                              ),
                            );
                          }
                        }
                      },
                icon: const Icon(Icons.power_settings_new),
                label: Text(tr('停止本地主机…', 'Stop local host…')),
              ),
            if (admin)
              OutlinedButton(
                onPressed: busy || !fresh ? null : createInvite,
                child: Text(tr('生成配对码', 'New pairing code')),
              ),
          ],
        ),
        if (invitation != null) ...[
          const SizedBox(height: 12),
          Text(tr('一次性配对码 · 5分钟有效', 'One-time code · 5 minutes')),
          Text(invitation!),
          Text(
            tr(
              '只分享给自己控制的设备。此版本仍限同机或模拟器。',
              'Only share with your own device. Local/simulator only.',
            ),
          ),
        ],
        if (admin && devices.isNotEmpty) ...[
          const Divider(),
          Text(tr('设备列表', 'Devices')),
          ...devices.map(
            (d) => ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(d['name'].toString()),
              subtitle: Text(
                d['revokedAt'] == null
                    ? tr('有效期有限', 'Time-limited')
                    : tr('已撤销', 'Revoked'),
              ),
              trailing: d['revokedAt'] == null
                  ? TextButton(
                      onPressed: busy || !fresh ? null : () => revokeDevice(d),
                      child: Text(tr('撤销', 'Revoke')),
                    )
                  : null,
            ),
          ),
        ],
      ],
    ),
  );
  Widget actionTile(Json a) {
    final id = a['id'] as String,
        s = a['status'] as String,
        isPending = s == 'pending',
        uncertain = pending[id];
    return panel(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title(a),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              Chip(
                label: Text(
                  isPending && uncertain != null
                      ? tr('待核实', 'Awaiting reconciliation')
                      : status(s),
                ),
              ),
            ],
          ),
          Text(
            tr(
              '只保存一条本地演练记录，不运行命令。',
              'Saves one local demo record; runs no command.',
            ),
          ),
          if (isPending)
            Text(
              uncertain == null
                  ? tr('等待你的决定 · 尚未执行', 'Awaiting your decision · not executed')
                  : tr(
                      '原审批结果待核实，以主机为准。',
                      'Prior decision needs reconciliation with host.',
                    ),
              style: Theme.of(context).textTheme.bodySmall,
            )
          else
            Text(
              '${tr('执行次数', 'Effect count')}: ${a['effectCount']} · Rev ${a['revision']}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(tr('审批详情', 'Approval details')),
                  content: SingleChildScrollView(
                    child: Text(
                      'ID: $id\nRevision: ${a['revision']}\nDigest: ${a['digest']}',
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(tr('关闭', 'Close')),
                    ),
                  ],
                ),
              ),
              icon: const Icon(Icons.info_outline, size: 15),
              label: Text(tr('查看详情', 'Details')),
            ),
          ),
          if (isPending) ...[
            const SizedBox(height: 12),
            if (uncertain != null)
              Text(
                tr(
                  '请求结果可能未知，只可按原决定重试；先同步。',
                  'Unknown response; refresh then retry same decision only.',
                ),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (uncertain == null || uncertain.choice == 'reject')
                  OutlinedButton(
                    onPressed: busy || !fresh
                        ? null
                        : () => perform(a, 'reject'),
                    child: Text(tr('拒绝', 'Reject')),
                  ),
                if (uncertain == null || uncertain.choice == 'approve')
                  FilledButton(
                    onPressed: busy || !fresh
                        ? null
                        : () => perform(a, 'approve'),
                    child: Text(tr('批准', 'Approve')),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget journal() => panel(
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        section(
          tr('审计日志', 'Audit journal'),
          tr('来自主机数据库；不是聊天记录。', 'From the host database, not chat history.'),
        ),
        if (events.isEmpty) Text(tr('暂无记录', 'No entries')),
        ...events.reversed
            .take(30)
            .map(
              (e) => ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('#${e['seq']} · ${e['kind']}'),
                subtitle: Text(
                  '${e['actionId'] ?? ''}\n${DateTime.fromMillisecondsSinceEpoch(e['at'] as int).toLocal()}',
                ),
              ),
            ),
      ],
    ),
  );
  @override
  Widget build(BuildContext context) => Shortcuts(
    shortcuts: const {
      SingleActivator(LogicalKeyboardKey.comma, meta: true):
          _OpenPreferencesIntent(),
      SingleActivator(LogicalKeyboardKey.comma, control: true):
          _OpenPreferencesIntent(),
    },
    child: Actions(
      actions: {
        _OpenPreferencesIntent: CallbackAction<_OpenPreferencesIntent>(
          onInvoke: (_) {
            unawaited(openPreferences());
            return null;
          },
        ),
      },
      child: Scaffold(
        appBar: workbench != null && !developer
            ? null
            : AppBar(
                title: Row(
                  children: [
                    Icon(
                      Icons.auto_awesome,
                      size: 19,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    const Text('天枢 Axis'),
                  ],
                ),
                actions: [
                  if (developer && workbench != null)
                    TextButton(
                      onPressed: () => setState(() => developer = false),
                      child: Text(tr('返回工作台', 'Back to workbench')),
                    ),
                  IconButton(
                    tooltip: tr('设置 (⌘,)', 'Settings (⌘,)'),
                    onPressed: openPreferences,
                    icon: const Icon(Icons.settings_outlined, size: 20),
                  ),
                  TextButton(
                    onPressed: widget.onLanguage,
                    child: Text(tr('EN', '中文')),
                  ),
                ],
              ),
        body: SafeArea(
          child: snapshot == null
              ? LayoutBuilder(
                  builder: (ctx, c) => SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 480),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SizedBox(height: c.maxHeight > 640 ? 42 : 8),
                            Icon(
                              Icons.auto_awesome,
                              color: Theme.of(context).colorScheme.primary,
                              size: 36,
                            ),
                            const SizedBox(height: 14),
                            Text(
                              tr('你的 AI 工作台', 'Your AI workspace'),
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              tr(
                                '一个地方，管理项目、会话与审批。',
                                'One place for projects, conversations and approvals.',
                              ),
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 20),
                            if (Platform.isMacOS &&
                                widget.useNativeCredential &&
                                widget.autoLaunchLocalHost) ...[
                              OutlinedButton.icon(
                                onPressed: launchBusy || busy
                                    ? null
                                    : launchLocalHost,
                                icon: const Icon(
                                  Icons.power_settings_new,
                                  size: 18,
                                ),
                                label: Text(tr('启动本地主机', 'Start local host')),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                hostLaunchHint,
                                style: Theme.of(context).textTheme.bodySmall,
                                textAlign: TextAlign.center,
                              ),
                              const SizedBox(height: 12),
                            ],
                            connectPanel(),
                            if (message.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: Text(
                                  message,
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ),
                            const SizedBox(height: 16),
                            Text(
                              tr(
                                '首次连接仍需本机令牌（不是 API Key）。如启动器不可用，可用 scripts/launch-local-demo.command。实体手机连接仍在开发。',
                                'First connection still requires a local token (not an API key). If the launcher is unavailable, use scripts/launch-local-demo.command. Physical phone connection is in development.',
                              ),
                              style: Theme.of(context).textTheme.bodySmall,
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                )
              : workbench != null && !developer
              ? AxisWorkbench(
                  data: workbench!,
                  english: widget.english,
                  fresh: fresh,
                  busy: busy,
                  admin: admin,
                  deviceName: (snapshot?['device']?['name'] ?? '').toString(),
                  host: address.text,
                  sequence: (snapshot?['sequence'] as int?) ?? 0,
                  notice: message,
                  onSelect: selectSession,
                  onCreateProject: createProject,
                  onCreateSession: createSession,
                  onSend: sendWorkspaceMessage,
                  onRequestApproval: createWorkspaceApproval,
                  onRefresh: () => unawaited(refresh()),
                  onRecoverHost:
                      Platform.isMacOS &&
                          widget.autoLaunchLocalHost &&
                          widget.useNativeCredential &&
                          localHostState == 'requested'
                      ? () => unawaited(launchLocalHost())
                      : null,
                  onDeveloper: () => setState(() => developer = true),
                  onPreferences: openPreferences,
                  approvalTile: actionTile,
                )
              : LayoutBuilder(
                  builder: (ctx, constraints) {
                    final side = Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        KeyedSubtree(
                          key: const ValueKey("connect-panel"),
                          child: connectPanel(),
                        ),
                        if (snapshot != null) ...[
                          const SizedBox(height: 16),
                          KeyedSubtree(
                            key: const ValueKey("state-panel"),
                            child: statePanel(),
                          ),
                        ],
                        const SizedBox(height: 16),
                        journal(),
                      ],
                    );
                    final main = Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        section(
                          snapshot == null
                              ? tr('欢迎使用天枢', 'Welcome to Axis')
                              : tr(
                                  '开发者工具 · 审批实验台',
                                  'Developer tools · Approval lab',
                                ),
                          snapshot == null
                              ? tr(
                                  '先连接本地主机，进入项目、会话和聊天工作台。无需申请 API Key。',
                                  'Connect to the local host to open projects, conversations and chat. No API key needed.',
                                )
                              : tr(
                                  '保留 M1 协议验证，不代表真实引擎已接入。',
                                  'M1 protocol verification; no real AI engines.',
                                ),
                        ),
                        if (message.isNotEmpty)
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Text(message),
                            ),
                          ),
                        if (busy) const LinearProgressIndicator(),
                        if (developerActions.isEmpty)
                          panel(
                            Text(
                              tr(
                                snapshot == null
                                    ? '首次使用：先运行 scripts/launch-local-demo.command，连接自己的本机令牌。手机模拟器可使用配对码。'
                                    : '这里保留独立的 A/B 审批实验，不影响工作台聊天。',
                                snapshot == null
                                    ? 'First use: start scripts/launch-local-demo.command and connect with the local token. Simulator can pair with a code.'
                                    : 'Independent A/B approval lab, separate from workbench chat.',
                              ),
                            ),
                          ),
                        for (final a in developerActions) ...[
                          const SizedBox(height: 10),
                          actionTile(a),
                        ],
                      ],
                    );
                    return SingleChildScrollView(
                      padding: const EdgeInsets.all(18),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1160),
                          child: constraints.maxWidth > 700
                              ? Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(flex: 4, child: side),
                                    const SizedBox(width: 20),
                                    Expanded(flex: 6, child: main),
                                  ],
                                )
                              : Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    side,
                                    const SizedBox(height: 20),
                                    main,
                                  ],
                                ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ),
    ),
  );
}
