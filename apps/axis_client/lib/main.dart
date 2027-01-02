import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';

import 'axis_api.dart';
import 'local_workbench_candidate.dart';
import 'local_model_settings_presentation.dart';
import 'approval_presentation.dart';
import 'axis_theme.dart';
import 'conversation_export.dart';
import 'conversation_export_flow.dart';
import 'local_model_status.dart';
import 'local_project_preview_flow.dart';
import 'mutation_recovery.dart';
import 'outbox.dart';
import 'outbox_session.dart';
import 'outbox_recovery_panel.dart';
import 'preferences.dart';
import 'remote_axis_home.dart';
import 'remote_devices_dialog.dart';
import 'workbench.dart';
import 'workspace_settings.dart';

void main() => runApp(
  AxisApp(integratedMacChrome: Platform.isMacOS, remoteMobile: Platform.isIOS),
);
typedef ApiFactory = AxisApi Function(String);
typedef CredentialProvider = Future<String?> Function(bool pairing);

class AxisApp extends StatefulWidget {
  const AxisApp({
    super.key,
    this.apiFactory = AxisApi.new,
    this.integratedMacChrome = false,
    this.remoteMobile = false,
    this.useNativeCredential,
    this.credentialProvider,
    this.outboxStore,
    this.appearanceStore,
    this.conversationSavePlatform,
    this.initialAddress = const String.fromEnvironment(
      'AXIS_LOCAL_ENDPOINT',
      defaultValue: 'http://127.0.0.1:8788',
    ),
    this.requireManagedHostProof = true,
    this.autoLaunchLocalHost = true,
    this.allowLocalWorkbenchCandidate = false,
  });
  final String initialAddress;
  final bool requireManagedHostProof,
      autoLaunchLocalHost,
      allowLocalWorkbenchCandidate;
  final bool integratedMacChrome;
  final bool remoteMobile;
  final bool? useNativeCredential;
  final CredentialProvider? credentialProvider;
  final OutboxStore? outboxStore;
  final AppearanceStore? appearanceStore;
  // Synthetic test dependency. Production resolves native availability only
  // for a verified local administrator workbench.
  final ConversationSavePlatform? conversationSavePlatform;
  final ApiFactory apiFactory;
  @override
  State<AxisApp> createState() => _AxisAppState();
}

class _AxisAppState extends State<AxisApp> {
  final _appearance = ValueNotifier(const AxisAppearance());
  final _appearanceFailure = ValueNotifier(false);
  bool get english => _appearance.value.english;
  ThemeMode get mode => _appearance.value.themeMode;
  bool get appearanceStorageFailed => _appearanceFailure.value;
  late final AppearanceStore? _appearanceStore =
      widget.appearanceStore ??
      (Platform.isMacOS ? const NativeAppearanceStore() : null);
  int _appearanceGeneration = 0;
  Future<void> _appearanceQueue = Future.value();

  @override
  void initState() {
    super.initState();
    unawaited(_loadAppearance());
  }

  Future<void> _loadAppearance() async {
    final store = _appearanceStore;
    if (store == null) return;
    final generation = _appearanceGeneration;
    try {
      final selected = await store.load();
      if (selected != null && mounted && generation == _appearanceGeneration) {
        setState(() => _appearance.value = selected);
      }
    } catch (_) {
      /* Defaults remain usable; don't block login. */
    }
  }

  void _changeAppearance({ThemeMode? theme, bool? language}) {
    final generation = ++_appearanceGeneration;
    final value = _appearance.value.copyWith(
      themeMode: theme,
      english: language,
    );
    setState(() => _appearance.value = value);
    final store = _appearanceStore;
    if (store == null) return;
    // User changes take precedence over late loads; serialize saves so a
    // slower old change cannot overwrite the latest one.
    _appearanceQueue = _appearanceQueue.then((_) async {
      bool saved = false;
      try {
        saved = await store.save(value);
      } catch (_) {}
      if (mounted &&
          generation == _appearanceGeneration &&
          appearanceStorageFailed == saved) {
        setState(() => _appearanceFailure.value = !saved);
      }
    });
  }

  @override
  void dispose() {
    _appearance.dispose();
    _appearanceFailure.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: '天枢 Axis',
    debugShowCheckedModeBanner: false,
    theme: AxisTheme.create(Brightness.light),
    darkTheme: AxisTheme.create(Brightness.dark),
    themeMode: mode,
    home: widget.remoteMobile
        ? Builder(
            builder: (inner) => RemoteAxisHome(
              english: english,
              onPreferences: () => unawaited(
                showDialog<void>(
                  context: inner,
                  builder: (_) => AxisPreferences(
                    english: english,
                    mode: mode,
                    onLanguage: (value) => _changeAppearance(language: value),
                    onTheme: (value) => _changeAppearance(theme: value),
                    isMac: false,
                    storageFailed: appearanceStorageFailed,
                    appearanceListenable: _appearance,
                    appearanceFailureListenable: _appearanceFailure,
                  ),
                ),
              ),
            ),
          )
        : AxisHome(
            integratedMacChrome: widget.integratedMacChrome,
            english: english,
            mode: mode,
            onTheme: (value) => _changeAppearance(theme: value),
            onLanguage: (value) => _changeAppearance(language: value),
            appearanceListenable: _appearance,
            appearanceFailureListenable: _appearanceFailure,
            appearanceStorageFailed: appearanceStorageFailed,
            apiFactory: widget.apiFactory,
            useNativeCredential: widget.useNativeCredential ?? Platform.isMacOS,
            credentialProvider: widget.credentialProvider,
            outboxStore: widget.outboxStore,
            conversationSavePlatform: widget.conversationSavePlatform,
            initialAddress: widget.initialAddress,
            requireManagedHostProof: widget.requireManagedHostProof,
            autoLaunchLocalHost: widget.autoLaunchLocalHost,
            allowLocalWorkbenchCandidate: widget.allowLocalWorkbenchCandidate,
          ),
  );
}

class AxisHome extends StatefulWidget {
  const AxisHome({
    super.key,
    required this.english,
    this.integratedMacChrome = false,
    required this.onLanguage,
    required this.mode,
    required this.onTheme,
    this.appearanceStorageFailed = false,
    this.appearanceListenable,
    this.appearanceFailureListenable,
    required this.apiFactory,
    required this.useNativeCredential,
    this.credentialProvider,
    this.outboxStore,
    this.conversationSavePlatform,
    required this.initialAddress,
    required this.requireManagedHostProof,
    required this.autoLaunchLocalHost,
    this.allowLocalWorkbenchCandidate = false,
  });
  final String initialAddress;
  final bool requireManagedHostProof,
      autoLaunchLocalHost,
      allowLocalWorkbenchCandidate;
  final bool useNativeCredential;
  final bool integratedMacChrome;
  final CredentialProvider? credentialProvider;
  final OutboxStore? outboxStore;
  final ConversationSavePlatform? conversationSavePlatform;
  final bool english;
  final ValueChanged<bool> onLanguage;
  final ValueListenable<AxisAppearance>? appearanceListenable;
  final ValueListenable<bool>? appearanceFailureListenable;
  final ThemeMode mode;
  final bool appearanceStorageFailed;
  final ValueChanged<ThemeMode> onTheme;
  final ApiFactory apiFactory;
  @override
  State<AxisHome> createState() => _AxisHomeState();
}

typedef _LocalExportScope = ({
  AxisApi target,
  String runtime,
  String journal,
  String project,
  String session,
});

typedef _LocalProjectPreviewScope = ({
  AxisApi target,
  ({String runtimeId, String instanceId, String journalId, int port}) identity,
  String project,
  String session,
});

class _OpenPreferencesIntent extends Intent {
  const _OpenPreferencesIntent();
}

class _AxisHomeState extends State<AxisHome> {
  late final address = TextEditingController(text: widget.initialAddress);
  final credential = TextEditingController(),
      name = TextEditingController(text: 'Axis device');
  final connectFocus = FocusNode(debugLabel: 'connect action');
  bool pairing = false, busy = false, fresh = false, developer = false;
  bool showConnectionOptions = false;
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
  bool backgroundSync = false,
      preferencesOpen = false,
      remoteDevicesOpen = false;
  int syncGeneration = 0;
  final localModels = LocalModelStatusController();
  final workspaceSettings = WorkspaceSettingsController();
  static const _nativeProjectPreview = NativeLocalProjectPreview();
  _LocalProjectPreviewScope? _nativeProjectPreviewScope;
  int _nativeProjectPreviewEpoch = 0;
  bool _nativeProjectPreviewAllowed = false, _nativeProjectPreviewOpen = false;
  static const _nativeExport = NativeConversationSavePlatform();
  _LocalExportScope? _nativeExportScope;
  int _nativeExportEpoch = 0;
  bool _nativeExportAllowed = false;
  static const preferencesChannel = MethodChannel('axis/preferences');
  static const localHostChannel = MethodChannel('axis/local-host');
  static const credentialChannel = MethodChannel('axis/credential');
  bool rememberedCredential = false;
  late bool automaticEntryChecking = automaticEntryEligible;
  int automaticEntryGeneration = 0;
  AxisApi? automaticEntryTarget;
  String credentialNotice = '';
  int credentialStatusGeneration = 0;
  bool recoverySupported = false, historySupported = false;
  bool candidateConnection = false;
  CandidateWorkbenchState? candidateState;
  final candidateModelSettings = ValueNotifier(
    CandidateModelSettingsState.none,
  );
  void _publishCandidateModelSettings() {
    if (!mounted) return;
    candidateModelSettings.value = candidateModelSettingsState(
      connected: candidateConnection,
      verified:
          fresh &&
          (api?.localCandidateAvailable ?? false) &&
          snapshot?['device']?['id'] == 'host-admin' &&
          admin,
      state: candidateState,
      recoveryUnconfirmed: !outbox.ready || outbox.entries.isNotEmpty,
    );
  }

  String? candidateSettledRequestId;
  bool get candidateEligible =>
      widget.allowLocalWorkbenchCandidate &&
      Platform.isMacOS &&
      widget.requireManagedHostProof &&
      !widget.autoLaunchLocalHost &&
      widget.credentialProvider != null &&
      widget.outboxStore != null &&
      widget.useNativeCredential;
  bool get candidateCanSend =>
      candidateConnection &&
      fresh &&
      !busy &&
      (api?.localCandidateAvailable ?? false) &&
      candidateState?.canSend == true &&
      candidateState?.sessionId == selectedSessionId &&
      outbox.ready &&
      outbox.entries.isEmpty;
  void clearCandidate() {
    candidateConnection = false;
    candidateState = null;
    candidateSettledRequestId = null;
    _publishCandidateModelSettings();
  }

  Future<void> reconcileCandidate(
    AxisApi target,
    bool Function() current,
  ) async {
    final local = candidateState;
    if (!candidateConnection || local == null || !current() || !outbox.ready) {
      return;
    }
    for (final entry in List.of(outbox.entries)) {
      if (entry.kind != OutboxKind.message ||
          entry.target != local.sessionId ||
          !outboxCurrent(target, entry.scope)) {
        continue;
      }
      try {
        final receipt = await target.candidateLookup(
          entry.target,
          entry.requestId,
          entry.digest,
        );
        if (!current() ||
            !outboxCurrent(target, entry.scope) ||
            outbox.entry(entry.requestId) != entry) {
          return;
        }
        if (local.confirms(receipt, entry.requestId, entry.digest)) {
          await finishOutbox(entry);
          if (!current() ||
              !outboxCurrent(target, entry.scope) ||
              outbox.entry(entry.requestId) != null) {
            return;
          }
          setState(() {
            candidateSettledRequestId = entry.requestId;
            message = tr(
              '已从本机日志核实真实回复。',
              'Verified local reply in the host journal.',
            );
          });
        }
      } catch (_) {
        /* Retain exact intent; never repost. */
      }
    }
    if (current() && outbox.ready) {
      setState(() {
        outbox.retryable.clear();
        outboxNotice = outbox.entries.isNotEmpty
            ? tr(
                '原本机请求待核实，仅重新读取，不会再次发送。',
                'Original local request unconfirmed; read only, never resend.',
              )
            : '';
      });
    }
    _publishCandidateModelSettings();
  }

  bool get durableRequired =>
      widget.requireManagedHostProof || widget.outboxStore != null;
  late final OutboxSession outbox = OutboxSession(
    widget.outboxStore ??
        (Platform.isMacOS && widget.requireManagedHostProof
            ? NativeOutboxStore()
            : null),
  );
  String outboxNotice = '';
  bool get durableBaseAllowed =>
      !durableRequired || (outbox.ready && outbox.restored.isEmpty);
  bool get newWorkspaceAllowed =>
      !candidateConnection &&
      durableBaseAllowed &&
      (!durableRequired ||
          !outbox.entries.any((entry) => entry.kind == OutboxKind.decision));
  Set<String> get unconfirmedDecisionIds => {
    ...pending.keys,
    ...outbox.entries
        .where((e) => e.kind == OutboxKind.decision)
        .map((e) => e.target),
  };
  bool get recoveryVisible =>
      durableRequired &&
      (!outbox.ready ||
          outbox.restored.isNotEmpty ||
          outbox.foreignCount > 0 ||
          outboxNotice.isNotEmpty);

  OutboxScope? verifiedScope(AxisApi target) {
    final runtime = target.verifiedRuntimeId,
        journal = target.verifiedJournalId;
    if (!recoverySupported ||
        runtime == null ||
        journal == null ||
        snapshot?['device']?['id'] != 'host-admin' ||
        !admin) {
      return null;
    }
    return OutboxScope(runtimeId: runtime, journalId: journal);
  }

  bool outboxCurrent(AxisApi target, OutboxScope scope) =>
      mounted &&
      api == target &&
      verifiedScope(target) == scope &&
      outbox.scope == scope;

  void outboxIssue(String zh, String en) {
    if (mounted) setState(() => outboxNotice = tr(zh, en));
  }

  // A receipt lookup cannot dispatch: it carries only the stored digest and
  // stable binding, so it also works after the original text is gone.
  Future<Json?> lookupOutbox(AxisApi target, OutboxEntry entry) =>
      entry.kind == OutboxKind.decision
      ? target.decisionReceipt(
          decisionBinding(entry),
          entry.choice!,
          entry.requestId,
        )
      : target.workspaceReceiptDigest(
          entry.kind.wireName,
          entry.target,
          entry.digest,
          entry.requestId,
        );

  Json decisionBinding(OutboxEntry entry) => {
    'id': entry.target,
    'revision': entry.revision,
    'digest': entry.digest,
  };

  bool receiptMatches(OutboxEntry entry, Json result) {
    try {
      switch (entry.kind) {
        case OutboxKind.project:
          receiptId(result['projectId']);
          break;
        case OutboxKind.session:
          receiptId(result['sessionId']);
          break;
        case OutboxKind.message:
          if (result['sessionId'] != entry.target) return false;
          receiptId(result['messageId']);
          receiptId(result['replyId']);
          break;
        case OutboxKind.demoApproval:
          if (result['sessionId'] != entry.target) return false;
          receiptId(result['actionId']);
          break;
        case OutboxKind.decision:
          return decisionMatches(result, decisionBinding(entry), entry.choice!);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Json? visibleAction(OutboxEntry entry) {
    for (final action in [
      ...actions,
      ...((workbench?['actions'] as List?) ?? []).cast<Json>(),
    ]) {
      if (action['id'] == entry.target &&
          action['revision'] == entry.revision &&
          action['digest'] == entry.digest) {
        return action;
      }
    }
    return null;
  }

  bool retryTargetExists(OutboxEntry entry) => switch (entry.kind) {
    OutboxKind.project => true,
    OutboxKind.session =>
      ((workbench?['projects'] as List?) ?? []).cast<Json>().any(
        (p) => p['id'] == entry.target,
      ),
    OutboxKind.message || OutboxKind.demoApproval =>
      ((workbench?['sessions'] as List?) ?? []).cast<Json>().any(
        (s) => s['id'] == entry.target,
      ),
    OutboxKind.decision => visibleAction(entry)?['status'] == 'pending',
  };

  Future<void> finishOutbox(OutboxEntry? entry) async {
    if (entry == null) return;
    final target = api;
    try {
      await outbox.confirm(entry);
    } catch (_) {
      if (!mounted || api != target || outbox.scope != entry.scope) return;
      outboxIssue(
        '主机结果已确认，但本机恢复记录暂时无法清理；请刷新查证，不要重发。',
        'Host result confirmed, but local recovery storage could not be cleared. Refresh; do not resend.',
      );
    }
  }

  Future<void> loadAndReconcileOutbox(AxisApi target) async {
    if (!durableRequired) return;
    final scope = verifiedScope(target);
    if (scope == null || outbox.store == null) {
      outbox.reset();
      outboxIssue(
        '此主机或设备未提供已验证的持久恢复能力，当前仅可查看本机记录。请使用新版本机主机。',
        'Verified durable recovery is unavailable on this host or device. View local records only; use the updated local host.',
      );
      return;
    }
    try {
      await outbox.load(scope);
    } catch (_) {
      outboxIssue(
        '本机恢复记录无法安全读取，已暂停所有新请求。请刷新；不要删除未知记录。',
        'Local recovery records could not be read safely. New requests paused. Refresh; do not delete unknown records.',
      );
      return;
    }
    if (!outboxCurrent(target, scope)) return;
    if (candidateConnection) {
      await reconcileCandidate(
        target,
        () => mounted && api == target && outboxCurrent(target, scope),
      );
      return;
    }
    var commits = 0, terminal = 0, staleDecision = false;
    // Only restored records are checked here. In-process drafts keep their
    // original callback key and can recover via the existing Retry control.
    for (final entry in outbox.restored) {
      if (!outboxCurrent(target, scope) || !outbox.ready) break;
      try {
        final receipt = await lookupOutbox(target, entry);
        if (!outboxCurrent(target, scope)) return;
        if (receipt != null) {
          if (!receiptMatches(entry, receipt)) continue;
          if (entry.kind == OutboxKind.decision &&
              visibleAction(entry)?['status'] == 'pending') {
            // A snapshot that predates this valid receipt cannot reopen the
            // opposite choice. Wait for a new authoritative terminal card.
            staleDecision = true;
            continue;
          }
          await finishOutbox(entry);
          commits++;
        } else if (entry.kind == OutboxKind.decision &&
            [
              'succeeded',
              'rejected',
            ].contains(visibleAction(entry)?['status'])) {
          // Snapshot read before the lookup; this exact action is terminal.
          // The original key was not recorded, so never claim our choice won.
          await finishOutbox(entry);
          terminal++;
        } else if (retryTargetExists(entry)) {
          outbox.retryable.add(entry.requestId);
        }
      } catch (_) {
        /* No write or auto-retry on conflict/unknown. */
      }
    }
    if (!outboxCurrent(target, scope)) return;
    if (outbox.ready) {
      setState(() {
        outboxNotice = outbox.restored.isNotEmpty
            ? staleDecision
                  ? tr(
                      '原审批已有确认回执，等待新状态同步；不允许再次或反向审批。',
                      'Original approval has a receipt; waiting for current state. No repeat or opposite decision.',
                    )
                  : tr(
                      '恢复记录尚未全部核实，先查证或明确按原请求重试。',
                      'Recovery pending. Verify or explicitly retry only the original request.',
                    )
            : outbox.foreignCount > 0
            ? tr(
                '有其他已绑定主机的恢复记录，必须连接原主机查证。',
                'Other journals have recovery records; connect to their original host.',
              )
            : '';
        if (commits + terminal > 0) {
          message = tr(
            '已查证上次请求结果（已确认 $commits，其他决定已结束 $terminal）；未自动发送。',
            'Prior requests reconciled ($commits confirmed, $terminal terminal by other decision); nothing resent.',
          );
        }
      });
    }
  }

  Future<OutboxEntry?> beforeMutation(
    AxisApi target,
    OutboxKind kind,
    String targetId,
    String digest,
    String key, {
    int? revision,
    String? choice,
  }) async {
    if (!durableRequired) {
      return null; // explicit isolated legacy demo/test route only
    }
    final scope = verifiedScope(target);
    if (scope == null ||
        !outboxCurrent(target, scope) ||
        !durableBaseAllowed ||
        !outbox.ready) {
      outboxIssue(
        '未能核实持久恢复身份或存在其他待恢复请求，本次未发送。',
        'Verified durable scope is unavailable or another recovery is pending; nothing sent.',
      );
      throw StateError('Outbox unavailable');
    }
    try {
      final entry = OutboxEntry(
        scope: scope,
        kind: kind,
        target: targetId,
        digest: digest,
        requestId: key,
        createdAt: DateTime.now().millisecondsSinceEpoch,
        revision: revision,
        choice: choice,
      );
      final stable = await outbox.prepare(entry);
      if (!outboxCurrent(target, scope)) {
        throw StateError('Scope changed before dispatch');
      }
      return stable;
    } catch (_) {
      outboxIssue(
        '不能可靠保存原请求记录，本次未发送。请刷新并查证。',
        'Could not securely save the original request; nothing sent. Refresh and verify.',
      );
      rethrow;
    }
  }

  Future<void> retryRestored(OutboxEntry entry, String? payload) async {
    if (candidateConnection ||
        busy ||
        !fresh ||
        api == null ||
        !outbox.ready ||
        !outbox.retryable.contains(entry.requestId)) {
      return;
    }
    final target = api!;
    if (!outboxCurrent(target, entry.scope) ||
        outbox.entry(entry.requestId) != entry ||
        outbox.liveKeys.contains(entry.requestId)) {
      return;
    }
    final value = entry.kind == OutboxKind.demoApproval
        ? 'demo_marker'
        : payload?.trim();
    if (entry.kind != OutboxKind.decision && !entry.matchesPayload(value)) {
      return;
    }
    await guarded(() async {
      final receipt = await lookupOutbox(target, entry);
      if (!outboxCurrent(target, entry.scope)) return;
      if (receipt != null) {
        if (!receiptMatches(entry, receipt)) {
          throw const FormatException('Invalid recovery receipt');
        }
        outbox.retryable.remove(entry.requestId);
        if (entry.kind != OutboxKind.decision) await finishOutbox(entry);
      } else {
        if (!retryTargetExists(entry)) {
          throw StateError('Target cannot be verified');
        }
        // User expressly confirmed the exact original payload/choice; re-sync
        // its durable metadata before dispatch, never generate a new key.
        await outbox.prepare(entry, live: false);
        if (!outboxCurrent(target, entry.scope)) return;
        final result = switch (entry.kind) {
          OutboxKind.project => await target.createProject(
            value!,
            entry.requestId,
          ),
          OutboxKind.session => await target.createSession(
            entry.target,
            value!,
            entry.requestId,
          ),
          OutboxKind.message => await target.sendMessage(
            entry.target,
            value!,
            entry.requestId,
          ),
          OutboxKind.demoApproval => await target.requestDemoApproval(
            entry.target,
            entry.requestId,
          ),
          OutboxKind.decision => await target.decide(
            decisionBinding(entry),
            entry.choice!,
            entry.requestId,
          ),
        };
        if (!outboxCurrent(target, entry.scope) ||
            !receiptMatches(entry, result)) {
          throw const FormatException('Invalid recovery receipt');
        }
        if (entry.kind != OutboxKind.decision) await finishOutbox(entry);
      }
      await sync(target);
      await loadAndReconcileOutbox(target);
      if (mounted && outbox.ready) {
        setState(
          () => message = tr('已核实原请求结果。', 'Original request confirmed.'),
        );
      }
    });
  }

  bool get nativeRemember =>
      Platform.isMacOS &&
      widget.useNativeCredential &&
      widget.credentialProvider == null &&
      widget.requireManagedHostProof;

  static const automaticEndpoint = 'http://127.0.0.1:8788';
  bool get automaticEntryEligible =>
      nativeRemember &&
      widget.integratedMacChrome &&
      widget.autoLaunchLocalHost &&
      !widget.allowLocalWorkbenchCandidate &&
      widget.initialAddress == automaticEndpoint;

  Json automaticCredentialOptions() => {
    'pairing': false,
    'managed': true,
    'english': widget.english,
    'endpoint': automaticEndpoint,
  };

  bool validScopeHex(Object? v) =>
      v is String && v.length == 64 && RegExp(r'^[0-9a-f]{64}$').hasMatch(v);

  // A single bounded startup attempt. Only pre-credential health probes may
  // retry while the just-requested helper starts. No prompt, pairing, token
  // transmission before exact proof, or replay of business operations.
  Future<void> attemptAutomaticEntry() async {
    if (!automaticEntryChecking || !automaticEntryEligible) return;
    final generation = automaticEntryGeneration;
    AxisApi? target;
    bool current() =>
        mounted &&
        automaticEntryChecking &&
        generation == automaticEntryGeneration &&
        automaticEntryEligible &&
        address.text == automaticEndpoint &&
        !pairing &&
        api == null;
    try {
      await launchLocalHost().timeout(const Duration(seconds: 3));
      if (!current() || localHostState != 'requested') return;
      final options = automaticCredentialOptions();
      if (await credentialChannel
                  .invokeMethod<bool>('automaticEntryStatus', options)
                  .timeout(const Duration(seconds: 2)) !=
              true ||
          !current()) {
        return;
      }
      target = widget.apiFactory(automaticEndpoint);
      if (target.base.toString() != automaticEndpoint) {
        throw const FormatException('Automatic endpoint mismatch');
      }
      automaticEntryTarget = target;
      Json? health;
      for (var attempt = 0; attempt < 4 && current(); attempt++) {
        try {
          health = await target.health().timeout(const Duration(seconds: 2));
          break;
        } on TimeoutException {
          rethrow; // do not overlap a still-outstanding health probe
        } catch (_) {
          if (attempt < 3 && current()) {
            await Future<void>.delayed(const Duration(milliseconds: 350));
          }
        }
      }
      if (!current()) return;
      final capabilities = health?['capabilities'];
      if (health?['protocol'] != 1 ||
          health?['mode'] != 'local-demo-marker' ||
          capabilities is! List ||
          !capabilities.contains('host-proof-v1') ||
          !capabilities.contains('journal-proof-v1')) {
        throw const FormatException('Automatic host proof unavailable');
      }
      final restored = await credentialChannel
          .invokeMapMethod<String, dynamic>('restoreAutomatic', options)
          .timeout(const Duration(seconds: 3));
      if (!current()) return;
      final input = restored?['token'];
      final runtime = restored?['runtimeId'];
      final journal = restored?['journalId'];
      if (restored?.length != 3 ||
          input is! String ||
          input.length != 43 ||
          !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(input) ||
          !validScopeHex(runtime) ||
          !validScopeHex(journal)) {
        throw const FormatException('Automatic authorization unavailable');
      }
      await target
          .verifyAdminHost(input, health!)
          .timeout(const Duration(seconds: 4));
      if (!current()) return;
      if (target.verifiedRuntimeId != runtime ||
          target.verifiedJournalId != journal) {
        throw const AxisApiError(
          409,
          'journal_mismatch',
          'Automatic scope changed.',
        );
      }
      target.setToken(input);
      // Exact proof happened before bearer; AxisApi re-proves each request.
      // Do not publish a partially restored workbench or a wrong actor.
      final next = await target
          .stateFor(null)
          .timeout(const Duration(seconds: 5));
      if (!current()) return;
      if (next['device']?['id'] != 'host-admin' ||
          next['device']?['role'] != 'admin' ||
          next['workbench'] is! Json) {
        throw const FormatException('Unexpected automatic workbench scope');
      }
      final nextDevices = (await target.devices().timeout(
        const Duration(seconds: 5),
      ))['devices'];
      if (!current()) return;
      if (nextDevices is! List ||
          target.verifiedRuntimeId != runtime ||
          target.verifiedJournalId != journal) {
        throw const FormatException('Automatic scope changed');
      }
      final checkedDevices = nextDevices.cast<Json>().toList(growable: false);
      busy = true;
      api = target;
      automaticEntryTarget = null;
      recoverySupported = capabilities.contains('request-recovery-v1');
      historySupported = capabilities.contains('history-v1');
      selectedSessionId = null;
      pending.clear();
      credentialStatusGeneration++; // reject late initial status reply
      rememberedCredential = true;
      automaticEntryChecking = false;
      applySnapshot(next, nextDevices: checkedDevices);
      try {
        await loadAndReconcileOutbox(target);
      } finally {
        if (mounted && api == target) setState(() => busy = false);
      }
    } catch (e) {
      final failedPublished = mounted && target != null && api == target;
      if (failedPublished) {
        disconnect();
        setState(() => busy = false);
      }
      if (failedPublished || current()) {
        setState(
          () => credentialNotice =
              e is AxisApiError && e.code == 'journal_mismatch'
              ? tr(
                  '原本机日志身份已变化。已停止自动连接；请核实原主机或重新授权。',
                  'The original journal changed. Automatic entry stopped; verify the original host or authorize again.',
                )
              : tr(
                  '未能自动核验本地主机，请手动连接或重新授权。',
                  'Could not verify the local host automatically. Connect manually or authorize again.',
                ),
        );
      }
    } finally {
      if (target != null && api != target) target.close();
      if (identical(automaticEntryTarget, target)) automaticEntryTarget = null;
      if (mounted &&
          generation == automaticEntryGeneration &&
          automaticEntryChecking) {
        setState(() => automaticEntryChecking = false);
      }
    }
  }

  void cancelAutomaticEntry() {
    if (!automaticEntryChecking) return;
    automaticEntryGeneration++;
    automaticEntryTarget?.close();
    automaticEntryTarget = null;
    setState(() => automaticEntryChecking = false);
  }

  Widget automaticEntryPanel() => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Image.asset(
            'assets/axis_mark.png',
            width: 56,
            height: 56,
            excludeFromSemantics: true,
          ),
          const SizedBox(height: 20),
          const SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(height: 16),
          Text(tr('正在安全打开工作台…', 'Opening workspace securely…')),
          const SizedBox(height: 8),
          TextButton(
            onPressed: cancelAutomaticEntry,
            child: Text(tr('取消自动连接', 'Cancel automatic connection')),
          ),
        ],
      ),
    ),
  );

  Future<void> updateRememberedStatus() async {
    if (!nativeRemember) return;
    final generation = ++credentialStatusGeneration;
    bool saved = false;
    try {
      saved =
          await credentialChannel.invokeMethod<bool>('rememberedStatus') ??
          false;
    } catch (_) {
      /* Older native plugin: continue with manual login. */
    }
    if (mounted && generation == credentialStatusGeneration) {
      setState(() => rememberedCredential = saved);
    }
  }

  Future<Json?> credentialAuthorizationStatus() async {
    if (!nativeRemember) return null;
    try {
      return await credentialChannel.invokeMapMethod<String, dynamic>(
        'authorizationStatus',
      );
    } catch (_) {
      return null;
    } // explicit compatibility for old native plugins
  }

  String credentialReason(Object? reason) => switch (reason) {
    'create' || 'create_failed' => tr(
      '系统未能创建只读授权。',
      'The system could not create read-only authorization.',
    ),
    'resolve' || 'resolve_failed' || 'stale' => tr(
      '系统未能恢复原授权或授权已失效。',
      'The previous authorization could not be resolved or is stale.',
    ),
    'scope' || 'scope_denied' => tr(
      '系统未授予只读访问权限。',
      'The system did not grant read-only access.',
    ),
    'path' || 'path_mismatch' || 'managed_path_unavailable' => tr(
      '未能核对本安装的令牌文件。',
      'Could not verify this installation’s token file.',
    ),
    'file' || 'file_unreadable' || 'invalid_format' => tr(
      '令牌文件未通过安全读取检查。',
      'Token file did not pass safe read checks.',
    ),
    'storage' || 'write' || 'store_failed' || 'storage_unsafe' => tr(
      '本机无法安全保存授权记录。',
      'Local authorization storage could not be written safely.',
    ),
    _ => tr('本机文件授权未完成。', 'Local file authorization did not complete.'),
  };

  void presentCredentialOutcome(
    Json? status,
    bool committed, {
    bool autoEntryReady = false,
  }) {
    if (!mounted) return;
    final state = status?['state'];
    setState(() {
      if (!committed || state == 'save_failed') {
        credentialNotice =
            '${tr('已连接，但没有记住本机令牌文件。', 'Connected, but the local token file was not remembered.')} ${credentialReason(status?['reason'])}';
      } else if (state == 'restore_failed') {
        credentialNotice = tr(
          '已连接；原授权未能恢复，下次请重新选择并记住。',
          'Connected; previous authorization could not be restored. Choose and remember again next time.',
        );
      } else if (rememberedCredential && (state == 'saved' || state == null)) {
        credentialNotice = autoEntryReady
            ? tr(
                '✓ 已记住本机令牌文件授权；下次启动将安全核验后直接进入。',
                '✓ Local file authorization remembered. Next startup verifies the host automatically.',
              )
            : tr(
                '✓ 已记住本机令牌文件授权；下次仍可手动连接。',
                '✓ Local token file authorization remembered. Manual connection remains available.',
              );
      } else if (state == 'not_requested' || !rememberedCredential) {
        credentialNotice = tr(
          '本次为单次连接，未记住文件。下次可明确选择「选择并记住文件」。',
          'This connection is one-time. Next time choose “Choose and remember local token file…” if desired.',
        );
      } else {
        credentialNotice = '';
      }
    });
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
          () => credentialNotice = forgotten == true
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
          () => credentialNotice = tr(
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
      '已请求启动本地主机。连接时将先核验其身份。',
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

  Future<void> openPreferences({bool models = false}) async {
    if (!mounted ||
        preferencesOpen ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    cancelAutomaticEntry();
    preferencesOpen = true;
    _publishCandidateModelSettings();
    try {
      final launch = await showDialog<WorkspaceSettingsLaunch>(
        context: context,
        builder: (_) => AxisPreferences(
          english: widget.english,
          mode: widget.mode,
          onLanguage: widget.onLanguage,
          onTheme: widget.onTheme,
          isMac: Platform.isMacOS,
          initialModels: models,
          storageFailed: widget.appearanceStorageFailed,
          appearanceListenable: widget.appearanceListenable,
          appearanceFailureListenable: widget.appearanceFailureListenable,
          workspaceSettings: workspaceSettings,
          localModelStatus: localModels,
          candidateModelStatus: candidateModelSettings,
        ),
      );
      if (launch != null && mounted) {
        if (!workspaceSettings.launch(launch)) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                tr(
                  '工作区状态已变化，请核实后重新打开设置。',
                  'Workspace changed. Verify it, then reopen Settings.',
                ),
              ),
            ),
          );
        }
      }
    } finally {
      preferencesOpen = false;
    }
  }

  // A separate modal owns verified local control calls; pause background
  // polling so another host proof cannot race the administrator action.
  Future<void> openRemoteDevices() async {
    final target = api;
    if (!mounted ||
        target == null ||
        !admin ||
        !fresh ||
        busy ||
        remoteDevicesOpen ||
        !target.remoteAvailable ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    remoteDevicesOpen = true;
    syncGeneration++; // discard any older polling snapshot
    try {
      final until = DateTime.now().add(const Duration(seconds: 8));
      while (mounted &&
          api == target &&
          backgroundSync &&
          DateTime.now().isBefore(until)) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      if (!mounted ||
          api != target ||
          !admin ||
          !fresh ||
          busy ||
          backgroundSync ||
          ModalRoute.of(context)?.isCurrent != true) {
        if (mounted && api == target) {
          setState(
            () => message = tr(
              '请先刷新本地主机，再打开手机与设备。',
              'Refresh the local host before opening devices.',
            ),
          );
        }
        return;
      }
      await showRemoteDevicesDialog(
        context: context,
        api: target,
        english: widget.english,
        isCurrent: () =>
            mounted && remoteDevicesOpen && api == target && admin && fresh,
      );
    } finally {
      remoteDevicesOpen = false;
      if (mounted && api == target && !busy && !backgroundSync) {
        unawaited(poll());
      }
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
        if (mounted) {
          unawaited(
            automaticEntryChecking
                ? attemptAutomaticEntry()
                : launchLocalHost(),
          );
        }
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
      if (api != null && !busy && !backgroundSync && !remoteDevicesOpen) {
        unawaited(poll());
      }
    });
  }

  @override
  void didUpdateWidget(covariant AxisHome oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (automaticEntryChecking &&
        (!automaticEntryEligible ||
            oldWidget.initialAddress != widget.initialAddress ||
            !identical(oldWidget.apiFactory, widget.apiFactory))) {
      cancelAutomaticEntry();
    }
    if (oldWidget.integratedMacChrome != widget.integratedMacChrome ||
        oldWidget.requireManagedHostProof != widget.requireManagedHostProof ||
        !identical(
          oldWidget.conversationSavePlatform,
          widget.conversationSavePlatform,
        )) {
      _resolveNativeExport();
      _resolveNativeProjectPreview();
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    automaticEntryGeneration++;
    automaticEntryTarget?.close();
    localModels.dispose();
    candidateModelSettings.dispose();
    workspaceSettings.dispose();
    _invalidateNativeExport();
    _invalidateNativeProjectPreview();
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
        localModels.clear();
        _invalidateNativeExport();
        _invalidateNativeProjectPreview();
        setState(() {
          fresh = false;
          message = e is AxisApiError
              ? (e.code == 'journal_mismatch'
                    ? tr(
                        '主机日志身份已改变，暂停操作。仅连接原日志才可恢复。',
                        'Journal identity changed. Actions paused; reconnect to original journal.',
                      )
                    : e.code == 'unverified_host'
                    ? tr(
                        '主机身份未通过验证。没有发送令牌，请启动新版天枢主机后重试。',
                        'Host identity could not be verified. No token was sent. Start the updated host and retry.',
                      )
                    : tr(
                        '未能确认请求结果，请先核实连接与原请求状态。',
                        'Request outcome unconfirmed. Verify the connection and original request state first.',
                      ))
              : tr(
                  '连接或请求失败，状态未知。请重新同步，不要盲目重试。',
                  'Request failed; state unknown. Refresh before retrying.',
                );
        });
      }
    } finally {
      if (mounted) setState(() => busy = false);
      _publishCandidateModelSettings();
    }
  }

  // Polling is read-only and must not disable foreground controls. A snapshot
  // that started before navigation/mutation, disconnect, or another host may
  // never overwrite the foreground state. Device details refresh explicitly.
  Future<void> poll() async {
    final target = api;
    if (target == null || busy || backgroundSync || remoteDevicesOpen) return;
    backgroundSync = true;
    final generation = syncGeneration;
    final session = selectedSessionId;
    bool current() =>
        mounted &&
        api == target &&
        generation == syncGeneration &&
        !busy &&
        !remoteDevicesOpen &&
        selectedSessionId == session;
    try {
      final next = candidateConnection
          ? await target.candidateState(session)
          : await target.stateFor(session);
      if (!current()) return;
      final resolved = await reconcileDecisions(target, next, current);
      if (!current()) return;
      applySnapshot(next, clearNotice: !fresh);
      if (candidateConnection) {
        await reconcileCandidate(target, current);
      } else {
        await applyDecisionReconciliation(resolved, current);
      }
    } catch (_) {
      if (mounted &&
          api == target &&
          generation == syncGeneration &&
          !busy &&
          !remoteDevicesOpen) {
        localModels.clear();
        _invalidateNativeExport();
        _invalidateNativeProjectPreview();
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
      _publishCandidateModelSettings();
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

  Future<void> applyDecisionReconciliation(
    Map<String, String> resolved,
    bool Function() current,
  ) async {
    if (resolved.isEmpty || !current()) return;
    final target = api;
    final keys = <String, String>{};
    for (final id in resolved.keys) {
      if (!current()) return;
      final request = pending[id];
      if (request == null) continue;
      keys[id] = request.id;
      final saved = outbox.entry(request.id);
      if (saved != null &&
          target != null &&
          outboxCurrent(target, saved.scope)) {
        await finishOutbox(saved);
      }
    }
    if (!current() || api != target) return;
    setState(() {
      for (final id in resolved.keys) {
        if (pending[id]?.id == keys[id]) pending.remove(id);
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
    final next = candidateConnection
        ? await target.candidateState(selectedSessionId)
        : await target.stateFor(selectedSessionId);
    final nextDevices =
        !candidateConnection && next['device']?['role'] == 'admin'
        ? (await target.devices())['devices'] as List
        : const [];
    bool current() => mounted && api == target;
    if (!current()) return;
    final resolved = await reconcileDecisions(target, next, current);
    if (!current()) return;
    applySnapshot(next, nextDevices: nextDevices.cast<Json>());
    if (candidateConnection) {
      await reconcileCandidate(target, current);
    } else {
      await applyDecisionReconciliation(resolved, current);
    }
  }

  void applySnapshot(
    Json next, {
    List<Json>? nextDevices,
    bool clearNotice = true,
  }) {
    final local = candidateConnection
        ? CandidateWorkbenchState.parse(next)
        : null;
    setState(() {
      candidateState = local;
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
    _resolveNativeExport();
    _resolveNativeProjectPreview();
    _bindLocalModels();
    _publishCandidateModelSettings();
  }

  void _bindLocalModels() {
    final target = api, scope = api?.localInventoryScope;
    bool current() =>
        mounted &&
        Platform.isMacOS &&
        widget.integratedMacChrome &&
        widget.requireManagedHostProof &&
        workbench != null &&
        fresh &&
        snapshot?['device']?['id'] == 'host-admin' &&
        admin &&
        api == target &&
        scope != null &&
        target?.localInventoryScope == scope;
    if (target == null || scope == null || !current()) {
      if (localModels.bound) localModels.clear();
      return;
    }
    localModels.bind(target, scope, current);
  }

  Future<void> refresh() => guarded(() async {
    final a = api;
    if (a != null) {
      await sync(a);
      await loadAndReconcileOutbox(a);
    }
  });
  Future<void> connect() async {
    if (busy || api != null || automaticEntryChecking) return;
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
        final localCandidate = health['mode'] == candidateHealthMode;
        if (health['protocol'] != 1 ||
            (localCandidate
                ? !candidateEligible ||
                      usePairing ||
                      !(health['capabilities'] as List? ?? []).contains(
                        candidateCapability,
                      ) ||
                      !(health['capabilities'] as List? ?? []).contains(
                        'host-proof-v1',
                      ) ||
                      !(health['capabilities'] as List? ?? []).contains(
                        'journal-proof-v1',
                      )
                : health['mode'] != 'local-demo-marker')) {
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
            if (nativeRemember && !usePairing) {
              try {
                input = await credentialChannel.invokeMethod<String>(
                  'restoreRemembered',
                  options,
                );
              } catch (_) {
                /* fall back to an explicit prompt */
              }
              await updateRememberedStatus();
              if (input == null && mounted) {
                final state = await credentialAuthorizationStatus();
                if (state?['state'] == 'restore_failed' && mounted) {
                  setState(
                    () => credentialNotice =
                        '${tr('原授权无法恢复，需重新选择。', 'Previous authorization could not be restored; choose again.')} ${credentialReason(state?['reason'])}',
                  );
                }
              }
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
        if (localCandidate && !target.localCandidateAvailable) {
          throw const FormatException('Candidate proof missing');
        }
        api?.close();
        api = target;
        clearCandidate();
        candidateConnection = localCandidate;
        recoverySupported =
            localCandidate ||
            (health['capabilities'] as List? ?? []).contains(
              'request-recovery-v1',
            );
        historySupported =
            !localCandidate &&
            (health['capabilities'] as List? ?? []).contains('history-v1');
        selectedSessionId = null;
        pending.clear();
        await sync(target);
        await loadAndReconcileOutbox(target);
        if (!mounted || api != target || !fresh) return;
        if (nativeRemember && !usePairing) {
          // Persistence is optional and cannot turn a successful login into a
          // failure. Commit only after authenticated state has been obtained.
          try {
            final autoScope =
                automaticEntryEligible &&
                    endpoint == automaticEndpoint &&
                    !localCandidate &&
                    snapshot?['device']?['id'] == 'host-admin' &&
                    admin &&
                    fresh &&
                    validScopeHex(target.verifiedRuntimeId) &&
                    validScopeHex(target.verifiedJournalId)
                ? {
                    ...automaticCredentialOptions(),
                    'runtimeId': target.verifiedRuntimeId,
                    'journalId': target.verifiedJournalId,
                  }
                : null;
            nativeCommit =
                await credentialChannel.invokeMethod<bool>(
                  'commitRemembered',
                  autoScope,
                ) ==
                true;
            await updateRememberedStatus();
            final status = await credentialAuthorizationStatus();
            bool autoEntryReady = false;
            if (nativeCommit && autoScope != null) {
              try {
                autoEntryReady =
                    await credentialChannel.invokeMethod<bool>(
                      'automaticEntryMatches',
                      autoScope,
                    ) ==
                    true;
              } catch (_) {
                /* Older native bridge: remain manual. */
              }
            }
            presentCredentialOutcome(
              status,
              nativeCommit,
              autoEntryReady: autoEntryReady,
            );
          } on MissingPluginException {
            /* legacy native build */
          } catch (_) {
            presentCredentialOutcome(null, false);
          }
        }
      } catch (_) {
        target.close();
        if (api == target) {
          localModels.clear();
          _invalidateNativeExport();
          _invalidateNativeProjectPreview();
          api = null;
          snapshot = null;
          devices = [];
          clearCandidate();
          recoverySupported = false;
          historySupported = false;
          outbox.reset();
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
    localModels.clear();
    _invalidateNativeExport();
    _invalidateNativeProjectPreview();
    syncGeneration++;
    api?.close();
    setState(() {
      api = null;
      snapshot = null;
      selectedSessionId = null;
      developer = false;
      devices = [];
      fresh = false;
      clearCandidate();
      recoverySupported = false;
      historySupported = false;
      outbox.reset();
      outboxNotice = '';
      pending.clear();
      invitation = null;
      expiry = null;
      message = '';
      credentialNotice = '';
    });
  }

  bool decisionAllowed(String id) {
    if (!durableRequired) return true;
    if (!durableBaseAllowed) return false;
    final previous = pending[id];
    return outbox.entries.isEmpty ||
        (previous != null &&
            outbox.entries.every((e) => e.requestId == previous.id));
  }

  Future<void> perform(Json action, String choice) async {
    final id = action['id'] as String;
    if (candidateConnection ||
        !fresh ||
        busy ||
        api == null ||
        action['status'] != 'pending' ||
        !decisionAllowed(id)) {
      return;
    }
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
      if (ok != true ||
          !mounted ||
          !fresh ||
          busy ||
          api == null ||
          !decisionAllowed(id)) {
        return;
      }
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
      OutboxEntry? durable;
      final alreadyPersisted = outbox.entry(req.id) != null;
      try {
        durable = await beforeMutation(
          target,
          OutboxKind.decision,
          id,
          req.action['digest'] as String,
          req.id,
          revision: req.action['revision'] as int,
          choice: req.choice,
        );
      } catch (_) {
        if (!req.wasUncertain && !alreadyPersisted) pending.remove(id);
        rethrow;
      }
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
        await finishOutbox(durable);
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
            if (!alreadyPersisted) await finishOutbox(durable);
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

  Future<AxisHistoryPage> loadOlderHistory(
    String session,
    int beforeSeq,
    int limit,
  ) async {
    final target = api;
    final generation = syncGeneration;
    final journal = target?.verifiedJournalId;
    final runtime = target?.verifiedRuntimeId;
    final actor = snapshot?['device']?['id'];
    bool current() =>
        mounted &&
        api == target &&
        target?.verifiedJournalId == journal &&
        target?.verifiedRuntimeId == runtime &&
        snapshot?['device']?['id'] == actor &&
        selectedSessionId == session &&
        generation == syncGeneration &&
        fresh &&
        historySupported;
    if (target == null || !current()) {
      throw const AxisApiError(
        409,
        'history_scope_changed',
        'History context changed.',
      );
    }
    try {
      final result = await target.history(session, beforeSeq, limit);
      if (!current()) {
        throw const AxisApiError(
          409,
          'history_scope_changed',
          'History context changed.',
        );
      }
      return result;
    } catch (_) {
      if (!current()) {
        throw const AxisApiError(
          409,
          'history_scope_changed',
          'History context changed.',
        );
      }
      rethrow;
    }
  }

  _LocalExportScope? get localExportScope {
    final target = api;
    final session = selectedSessionId;
    final runtime = target?.verifiedRuntimeId;
    final journal = target?.verifiedJournalId;
    if (!widget.requireManagedHostProof ||
        !admin ||
        snapshot?['device']?['id'] != 'host-admin' ||
        !fresh ||
        !historySupported ||
        target == null ||
        target.base.host != '127.0.0.1' ||
        target.base.scheme != 'http' ||
        runtime == null ||
        journal == null ||
        session == null ||
        !AxisHistoryPage.validId(session) ||
        workbench?['selectedSessionId'] != session) {
      return null;
    }
    final project = exportProject(workbench, session);
    if (project == null) return null;
    return (
      target: target,
      runtime: runtime,
      journal: journal,
      project: project,
      session: session,
    );
  }

  _LocalProjectPreviewScope? get localProjectPreviewScope {
    final target = api, session = selectedSessionId;
    final identity = target?.localProjectPreviewIdentity;
    if (!Platform.isMacOS ||
        !widget.integratedMacChrome ||
        !widget.requireManagedHostProof ||
        !admin ||
        !fresh ||
        snapshot?['device']?['id'] != 'host-admin' ||
        candidateConnection ||
        target == null ||
        identity == null ||
        session == null ||
        workbench?['selectedSessionId'] != session) {
      return null;
    }
    final project = exportProject(workbench, session);
    if (project == null ||
        !validLocalProjectUuid(project) ||
        !validLocalProjectUuid(session)) {
      return null;
    }
    return (
      target: target,
      identity: identity,
      project: project,
      session: session,
    );
  }

  void _invalidateNativeProjectPreview() {
    final hadScope = _nativeProjectPreviewScope != null;
    _nativeProjectPreviewEpoch++;
    _nativeProjectPreviewScope = null;
    _nativeProjectPreviewAllowed = false;
    if (hadScope || _nativeProjectPreviewOpen) {
      unawaited(_nativeProjectPreview.cancelAll());
    }
  }

  void _resolveNativeProjectPreview() {
    final scope = localProjectPreviewScope;
    if (scope == _nativeProjectPreviewScope) return;
    _invalidateNativeProjectPreview();
    if (scope == null) return;
    _nativeProjectPreviewScope = scope;
    final epoch = _nativeProjectPreviewEpoch;
    unawaited(() async {
      final allowed = await _nativeProjectPreview.availability();
      if (mounted &&
          epoch == _nativeProjectPreviewEpoch &&
          localProjectPreviewScope == scope &&
          allowed) {
        setState(() => _nativeProjectPreviewAllowed = true);
      }
    }());
  }

  bool get localProjectPreviewAvailable =>
      _nativeProjectPreviewAllowed &&
      _nativeProjectPreviewScope != null &&
      _nativeProjectPreviewScope == localProjectPreviewScope;

  Future<void> openLocalProjectPreview() async {
    final scope = localProjectPreviewScope;
    if (!localProjectPreviewAvailable ||
        scope == null ||
        _nativeProjectPreviewOpen ||
        busy ||
        remoteDevicesOpen ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _nativeProjectPreviewOpen = true;
    final epoch = _nativeProjectPreviewEpoch;
    bool current() =>
        mounted &&
        epoch == _nativeProjectPreviewEpoch &&
        localProjectPreviewAvailable &&
        localProjectPreviewScope == scope;
    try {
      final outcome = await _nativeProjectPreview.open(
        english: widget.english,
        isCurrent: current,
        verifyCurrent: () async {
          if (!current()) return false;
          final next = await scope.target.stateFor(scope.session);
          return current() &&
              next['device']?['id'] == 'host-admin' &&
              next['device']?['role'] == 'admin' &&
              next['workbench'] is Json &&
              next['workbench']['selectedSessionId'] == scope.session &&
              exportProject(next['workbench'] as Json, scope.session) ==
                  scope.project;
        },
      );
      if (mounted &&
          current() &&
          (outcome == LocalProjectPreviewOutcome.failed ||
              outcome == LocalProjectPreviewOutcome.changed)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              tr(
                '本机文件预览未完成，未保存授权。请核实后重新选择。',
                'Local preview not completed; no authorization retained. Verify and choose again.',
              ),
            ),
          ),
        );
      }
    } finally {
      _nativeProjectPreviewOpen = false;
    }
  }

  bool get _nativeExportEligible =>
      Platform.isMacOS &&
      widget.integratedMacChrome &&
      (widget.conversationSavePlatform == null ||
          widget.conversationSavePlatform is NativeConversationSavePlatform);

  void _invalidateNativeExport() {
    final hadScope = _nativeExportScope != null;
    _nativeExportEpoch++;
    _nativeExportScope = null;
    _nativeExportAllowed = false;
    if (hadScope) {
      unawaited(_nativeExport.cancelAll().catchError((Object _) {}));
    }
  }

  void _resolveNativeExport() {
    final scope = _nativeExportEligible ? localExportScope : null;
    if (scope == _nativeExportScope) return;
    _invalidateNativeExport();
    if (scope == null) return;
    _nativeExportScope = scope;
    final epoch = _nativeExportEpoch;
    unawaited(() async {
      final allowed = await _nativeExport.availability();
      // A timeout, malformed response or old connection never grants access.
      // No repeated probing on each poll; a new scope must establish its own.
      if (!mounted ||
          epoch != _nativeExportEpoch ||
          !_nativeExportEligible ||
          localExportScope != scope) {
        return;
      }
      if (allowed) setState(() => _nativeExportAllowed = true);
    }());
  }

  ConversationSavePlatform? get conversationSavePlatform {
    if (localExportScope == null) return null;
    final injected = widget.conversationSavePlatform;
    // Explicit fixture injection only; native implementations never bypass
    // platform policy or the strict availability response.
    if (injected != null && injected is! NativeConversationSavePlatform) {
      return injected;
    }
    return _nativeExportEligible &&
            _nativeExportAllowed &&
            _nativeExportScope == localExportScope
        ? _nativeExport
        : null;
  }

  bool get conversationExportAvailable => conversationSavePlatform != null;

  String? exportProject(Json? work, String session) {
    final rows = work?['sessions'];
    if (rows is! List) return null;
    final matches = rows
        .where((row) => row is Json && row['id'] == session)
        .toList();
    if (matches.length != 1) return null;
    final project = (matches.single as Json)['projectId'];
    return project is String && AxisHistoryPage.validId(project)
        ? project
        : null;
  }

  Future<void> exportConversation() async {
    final platform = conversationSavePlatform;
    final target = api;
    final session = selectedSessionId;
    final runtime = target?.verifiedRuntimeId;
    final journal = target?.verifiedJournalId;
    if (!conversationExportAvailable ||
        busy ||
        remoteDevicesOpen ||
        platform == null ||
        target == null ||
        session == null ||
        runtime == null ||
        journal == null) {
      return;
    }
    final project = exportProject(workbench, session);
    if (project == null) return;
    await guarded(() async {
      final generation = syncGeneration;
      bool current() =>
          mounted &&
          api == target &&
          generation == syncGeneration &&
          target.verifiedRuntimeId == runtime &&
          target.verifiedJournalId == journal &&
          admin &&
          fresh &&
          historySupported &&
          selectedSessionId == session &&
          exportProject(workbench, session) == project &&
          identical(conversationSavePlatform, platform);
      bool exactSnapshot(Json value) =>
          value['device']?['id'] == 'host-admin' &&
          value['device']?['role'] == 'admin' &&
          value['workbench'] is Json &&
          value['workbench']['selectedSessionId'] == session &&
          exportProject(value['workbench'] as Json, session) == project;
      void notice(String zh, String en) {
        if (mounted && api == target && generation == syncGeneration) {
          setState(() => message = tr(zh, en));
        }
      }

      try {
        // Do not use a stale cached sidebar/session or a visible partial page.
        final until = DateTime.now().add(const Duration(seconds: 8));
        while (current() && backgroundSync && DateTime.now().isBefore(until)) {
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
        if (!current() || backgroundSync) {
          throw const ConversationExportException(
            ConversationExportError.scopeChanged,
          );
        }
        final next = await target.stateFor(session);
        final sequence = next['sequence'];
        if (!current() ||
            !exactSnapshot(next) ||
            sequence is! int ||
            sequence < 0) {
          throw const ConversationExportException(
            ConversationExportError.scopeChanged,
          );
        }
        final selected = ConversationExportSnapshot.capture(
          scope: (
            runtimeId: runtime,
            journalId: journal,
            actorId: 'host-admin',
            projectId: project,
            sessionId: session,
          ),
          workbench: next['workbench'] as Json,
          capturedAt: DateTime.now(),
        );
        final document = await selected.prepare(
          readHistory: loadOlderHistory,
          isCurrent: (_) => current(),
        );
        final outcome = await saveConversationDocument(
          document: document,
          platform: platform,
          english: widget.english,
          isCurrent: current,
          verifyCurrent: () async {
            if (!current()) return false;
            try {
              // The user may have kept the save panel open for a while. Prove
              // the local host/journal and selected session *again* before save.
              final confirmed = await target.stateFor(session);
              final latest = confirmed['sequence'];
              return current() &&
                  exactSnapshot(confirmed) &&
                  latest is int &&
                  latest >= sequence;
            } catch (_) {
              return false;
            }
          },
        );
        switch (outcome) {
          case ConversationSaveOutcome.saved:
            notice(
              '已导出 ${document.messageCount} 条会话消息（JSON）。',
              'Exported ${document.messageCount} conversation messages (JSON).',
            );
          case ConversationSaveOutcome.cancelled:
            break;
          case ConversationSaveOutcome.changed:
            if (platform is NativeConversationSavePlatform) {
              _invalidateNativeExport();
            }
            notice(
              '会话或主机状态已变更，未保存。',
              'Conversation or host changed. Nothing was saved.',
            );
          case ConversationSaveOutcome.failed:
            notice(
              '无法准备保存位置，请重新导出并选择可信的文件夹。',
              'Could not prepare the save destination. Start a new export and choose a trusted folder.',
            );
          case ConversationSaveOutcome.unknown:
            notice(
              '无法确认文件保存结果。请先查看所选位置，不要重复保存。',
              'Save result could not be confirmed. Check the chosen location before trying again.',
            );
        }
      } on ConversationExportException catch (e) {
        if (platform is NativeConversationSavePlatform &&
            e.code == ConversationExportError.scopeChanged) {
          _invalidateNativeExport();
        }
        if (e.code == ConversationExportError.tooLarge) {
          notice(
            '会话超过当前完整导出上限，未生成不完整文件。',
            'Conversation exceeds the current complete-export limit. No partial file was generated.',
          );
        } else {
          notice(
            '无法核实完整会话，未导出。请刷新后重新尝试。',
            'Could not verify the complete conversation. Nothing exported; refresh before trying again.',
          );
        }
      } catch (_) {
        notice(
          '无法准备完整会话导出，未保存。',
          'Could not prepare a complete conversation export. Nothing was saved.',
        );
      }
    });
  }

  void selectSession(String id) {
    if (!fresh || busy || api == null) return;
    if (selectedSessionId != id) {
      _invalidateNativeExport();
      _invalidateNativeProjectPreview();
    }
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
    if (busy || !fresh || api == null || !newWorkspaceAllowed) return outcome;
    var receiptConfirmed = false;
    await guarded(() async {
      final target = api!;
      OutboxEntry? durable;
      final alreadyPersisted = outbox.entry(key) != null;
      try {
        durable = await beforeMutation(
          target,
          OutboxKind.fromWire(kind),
          targetId,
          outboxPayloadDigest(payload),
          key,
        );
      } catch (_) {
        outcome = const MutationOutcome.rejected();
        rethrow;
      }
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
          if (!alreadyPersisted) await finishOutbox(durable);
        }
        rethrow;
      }
      if (!mounted || api != target) return;
      final value = confirmed(result);
      outcome = MutationOutcome.confirmed(value);
      receiptConfirmed = true;
      await finishOutbox(durable);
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
      if (selectedSessionId != value) {
        _invalidateNativeExport();
        _invalidateNativeProjectPreview();
      }
      selectedSessionId = value;
      return value;
    },
  );

  Future<MutationOutcome<bool>> sendWorkspaceMessage(
    String session,
    String body,
    String key,
  ) => candidateConnection
      ? sendCandidateMessage(session, body, key)
      : workspaceMutation(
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
            if (selectedSessionId != session) {
              _invalidateNativeExport();
              _invalidateNativeProjectPreview();
            }
            selectedSessionId = session;
            return true;
          },
        );

  Future<MutationOutcome<bool>> sendCandidateMessage(
    String session,
    String body,
    String key,
  ) async {
    if (!candidateCanSend ||
        !candidatePromptValid(body) ||
        candidateState?.sessionId != session ||
        api == null ||
        outbox.entry(key) != null) {
      // This invocation has not dispatched anything. Only a known empty
      // durable view can release the new draft; any residue stays locked.
      return outbox.ready && outbox.entries.isEmpty
          ? const MutationOutcome.rejected()
          : const MutationOutcome.unknown();
    }
    var provedNoDispatch = false;
    await guarded(() async {
      final target = api!;
      final originalScope = verifiedScope(target);
      final digest = outboxPayloadDigest(body);
      OutboxEntry? entry;
      try {
        entry = await beforeMutation(
          target,
          OutboxKind.message,
          session,
          digest,
          key,
        );
      } catch (_) {
        // The submit call has not been reached. A failing storage API may
        // nonetheless have persisted metadata, so re-read the store before
        // classifying a definitely rejected attempt.
        try {
          final records = await outbox.store!.list();
          provedNoDispatch =
              mounted &&
              api == target &&
              originalScope != null &&
              verifiedScope(target) == originalScope &&
              outbox.entries.isEmpty &&
              records.isEmpty;
        } catch (_) {
          /* No proof; retain exact intent. */
        }
        if (provedNoDispatch) return;
        rethrow;
      }
      if (entry == null || !outboxCurrent(target, entry.scope)) return;
      // A new durable intent is dispatched once. Never POST from recovery.
      await target.candidateSubmit(session, body, key);
      if (!mounted || api != target || !outboxCurrent(target, entry.scope)) {
        return;
      }
      await sync(target);
    });
    if (candidateSettledRequestId == key) {
      return const MutationOutcome.confirmed(true);
    }
    return provedNoDispatch
        ? const MutationOutcome.rejected()
        : const MutationOutcome.unknown();
  }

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
      if (selectedSessionId != session) {
        _invalidateNativeExport();
        _invalidateNativeProjectPreview();
      }
      selectedSessionId = session;
      return true;
    },
  );

  bool get devMutationAllowed =>
      !durableRequired || (outbox.ready && outbox.entries.isEmpty);
  Future<void> createDemo() => guarded(() async {
    if (!devMutationAllowed) return;
    final a = api!;
    await a.createDemo();
    await sync(a);
  });
  Future<void> createInvite() => guarded(() async {
    if (!devMutationAllowed) return;
    final r = await api!.createPairCode();
    if (mounted) {
      setState(() {
        invitation = r['code'] as String;
        expiry = r['expiresAt'] as int;
      });
    }
  });
  Future<void> revokeDevice(Json device) => guarded(() async {
    if (!devMutationAllowed) return;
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
  String title(Json a) => approvalTitleForDisplay(a, widget.english);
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
  Widget connectPanel() {
    final theme = Theme.of(context), colors = theme.colorScheme;
    final showOptions =
        !nativeRemember || pairing || showConnectionOptions || api != null;
    return panel(
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          section(
            tr('连接主机', 'Connect host'),
            tr(
              '由本地主机保管会话、权限与执行记录。',
              'Your local host owns conversations, permissions and execution records.',
            ),
          ),
          if (nativeRemember && api == null && !pairing)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: colors.surfaceContainer,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    rememberedCredential
                        ? Icons.verified_user_outlined
                        : Icons.lock_outline,
                    color: colors.primary,
                    size: 19,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      rememberedCredential
                          ? (automaticEntryEligible
                                ? tr(
                                    '已找到本机文件授权。本次连接核验并成功绑定原主机后，下次启动可自动进入；可随时取消记住。',
                                    'Remembered authorization found. Connect verifies and binds the original host; later startups can enter automatically. You may forget it at any time.',
                                  )
                                : tr(
                                    '已找到本机文件授权，点击连接后会再次核验。',
                                    'Remembered file authorization found; Connect verifies it before use.',
                                  ))
                          : (automaticEntryEligible
                                ? tr(
                                    '首次连接可选择并记住本机授权，供以后核验后自动进入。令牌原文不保存。',
                                    'On first connection, you may remember local access for future verified automatic entry. Token text is not stored.',
                                  )
                                : tr(
                                    '第一次连接时，可选择并记住本机令牌文件。令牌原文不保存。',
                                    'On first connection, you can choose and remember the local token file. Token text is not stored.',
                                  )),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
          if (nativeRemember && api == null) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: busy || pairing
                    ? null
                    : () => setState(
                        () => showConnectionOptions = !showConnectionOptions,
                      ),
                icon: Icon(
                  showOptions ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                ),
                label: Text(
                  tr('连接选项 · 主机与配对', 'Connection options · host and pairing'),
                ),
              ),
            ),
          ],
          if (!showOptions)
            Text(
              '${tr('主机', 'Host')}: ${address.text}',
              style: theme.textTheme.bodySmall,
            ),
          if (showOptions) ...[
            TextField(
              controller: address,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: tr('主机地址', 'Host address'),
                prefixIcon: const Icon(Icons.computer_outlined, size: 18),
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: pairing,
              onChanged: busy || api != null
                  ? null
                  : (v) => setState(() {
                      pairing = v;
                      credential.clear();
                      showConnectionOptions = true;
                    }),
              title: Text(
                tr('使用一次性配对码', 'Use one-time pairing code'),
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
          if (pairing) ...[
            TextField(
              controller: name,
              decoration: InputDecoration(labelText: tr('设备名称', 'Device name')),
            ),
            const SizedBox(height: 12),
          ],
          if (!widget.useNativeCredential)
            TextField(
              controller: credential,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: pairing
                    ? tr('配对码', 'Pairing code')
                    : tr('本机管理员令牌', 'Local admin token'),
                prefixIcon: const Icon(Icons.lock_outline, size: 18),
              ),
            )
          else if (!nativeRemember || pairing)
            Text(
              tr(
                '点击连接后，由 macOS 原生安全输入框接收令牌或配对码。',
                'Connect opens a native macOS secure credential prompt.',
              ),
              style: theme.textTheme.bodySmall,
            ),
          const SizedBox(height: 18),
          FilledButton.icon(
            focusNode: connectFocus,
            onPressed: busy || api != null ? null : () => unawaited(connect()),
            icon: Icon(busy ? Icons.sync : Icons.arrow_forward, size: 18),
            label: Text(
              api != null
                  ? tr('已连接', 'Connected')
                  : busy
                  ? tr('连接中', 'Connecting')
                  : tr('连接', 'Connect'),
            ),
          ),
          if (nativeRemember && rememberedCredential && !pairing)
            Align(
              alignment: Alignment.center,
              child: TextButton.icon(
                onPressed: busy ? null : forgetRememberedCredential,
                icon: const Icon(Icons.lock_outline, size: 16),
                label: Text(tr('取消记住本机令牌文件', 'Forget local token file')),
              ),
            ),
          if (!nativeRemember)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                tr(
                  '令牌仅在运行期间保留，不写入客户端文件。',
                  'Token remains in memory only; no client file storage.',
                ),
                style: theme.textTheme.bodySmall,
              ),
            ),
          if (credentialNotice.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(
                credentialNotice,
                key: const ValueKey('credential-notice'),
                style: theme.textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }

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
                onPressed: busy || !fresh || !devMutationAllowed
                    ? null
                    : createDemo,
                icon: const Icon(Icons.add),
                label: Text(tr('创建标记 A/B', 'Create markers A/B')),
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
                onPressed: busy || !fresh || !devMutationAllowed
                    ? null
                    : createInvite,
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
                      onPressed: busy || !fresh || !devMutationAllowed
                          ? null
                          : () => revokeDevice(d),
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
    final theme = Theme.of(context), colors = theme.colorScheme;
    final unresolved = unconfirmedDecisionIds.contains(id);
    final waiting = isPending && unresolved;
    final displayStatus = waiting
        ? tr('待核实', 'Awaiting reconciliation')
        : status(s);
    final statusIcon = waiting
        ? Icons.warning_amber_rounded
        : isPending
        ? Icons.schedule
        : s == 'succeeded'
        ? Icons.check_circle_outline
        : Icons.cancel_outlined;
    final statusColor = isPending
        ? colors.onTertiaryContainer
        : colors.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: colors.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title(a),
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 7),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 4,
            children: [
              Icon(statusIcon, size: 15, color: statusColor),
              Text(
                displayStatus,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: statusColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Text(
            tr(
              '只保存一条无害本地标记，不运行命令。',
              'Saves one harmless local marker; runs no command.',
            ),
            style: theme.textTheme.bodySmall,
          ),
          const SizedBox(height: 4),
          if (isPending)
            Text(
              !unresolved
                  ? tr('等待你的决定 · 尚未执行', 'Awaiting your decision · not executed')
                  : tr(
                      '原审批结果待核实，以主机为准。',
                      'Prior decision needs reconciliation with host.',
                    ),
              style: theme.textTheme.bodySmall,
            )
          else
            Text(
              '${tr('执行次数', 'Effect count')}: ${a['effectCount']} · Rev ${a['revision']}',
              style: theme.textTheme.bodySmall,
            ),
          if (unresolved)
            Padding(
              padding: const EdgeInsets.only(top: 9),
              child: Text(
                isPending
                    ? tr(
                        '请求结果可能未知，只可按原决定重试；先同步。',
                        'Unknown response; refresh then retry same decision only.',
                      )
                    : tr(
                        '主机已记录终态，原决定待核实，请同步。',
                        'Host recorded a terminal state; refresh to reconcile the original decision.',
                      ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onTertiaryContainer,
                ),
              ),
            ),
          const SizedBox(height: 5),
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
              style: TextButton.styleFrom(
                foregroundColor: colors.onSurfaceVariant,
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              ),
              icon: const Icon(Icons.info_outline, size: 15),
              label: Text(tr('查看详情', 'Details')),
            ),
          ),
          if (isPending && (!unresolved || uncertain != null)) ...[
            const Divider(height: 13),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (uncertain == null || uncertain.choice == 'reject')
                  OutlinedButton(
                    onPressed: busy || !fresh || !decisionAllowed(id)
                        ? null
                        : () => perform(a, 'reject'),
                    child: Text(tr('拒绝', 'Reject')),
                  ),
                if (uncertain == null || uncertain.choice == 'approve')
                  FilledButton(
                    onPressed: busy || !fresh || !decisionAllowed(id)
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
                toolbarHeight: widget.integratedMacChrome ? 40 : null,
                automaticallyImplyLeading: !widget.integratedMacChrome,
                leadingWidth: widget.integratedMacChrome ? 78 : null,
                leading: widget.integratedMacChrome
                    ? const SizedBox(key: ValueKey('axis-native-appbar-spacer'))
                    : null,
                titleSpacing: widget.integratedMacChrome ? 4 : null,
                title: Row(
                  children: [
                    Image.asset(
                      'assets/axis_mark.png',
                      width: 23,
                      height: 23,
                      excludeFromSemantics: true,
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        '天枢 Axis',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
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
                    onPressed: () => widget.onLanguage(!widget.english),
                    child: Text(tr('EN', '中文')),
                  ),
                ],
              ),
        body: SafeArea(
          child: automaticEntryChecking && snapshot == null
              ? automaticEntryPanel()
              : snapshot == null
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
                            Center(
                              child: Image.asset(
                                'assets/axis_mark.png',
                                width: 60,
                                height: 60,
                                excludeFromSemantics: true,
                              ),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              tr('天枢工作台', 'Axis workspace'),
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.headlineSmall
                                  ?.copyWith(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              tr(
                                '连接你的电脑，继续管理项目、会话与审批。',
                                'Connect your computer to manage projects, conversations and approvals.',
                              ),
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 20),
                            if (Platform.isMacOS &&
                                widget.useNativeCredential &&
                                widget.autoLaunchLocalHost) ...[
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerLow,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .outlineVariant,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        const Icon(
                                          Icons.computer_outlined,
                                          size: 18,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            tr('本地主机', 'Local host'),
                                            style: Theme.of(context)
                                                .textTheme
                                                .titleMedium,
                                          ),
                                        ),
                                        TextButton(
                                          onPressed: launchBusy || busy
                                              ? null
                                              : launchLocalHost,
                                          child: Text(
                                            tr('启动本地主机', 'Start local host'),
                                          ),
                                        ),
                                      ],
                                    ),
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        left: 26,
                                        bottom: 4,
                                      ),
                                      child: Text(
                                        hostLaunchHint,
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall,
                                      ),
                                    ),
                                  ],
                                ),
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
                                '本机授权 · 无需模型 API Key',
                                'Local authorization · no model API key',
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
              ? LayoutBuilder(
                  builder: (context, limits) => Column(
                    children: [
                      if (recoveryVisible)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: limits.maxHeight * .42 < 270
                                ? limits.maxHeight * .42
                                : 270,
                          ),
                          child: OutboxRecoveryPanel(
                            entries: outbox.restored,
                            compactWhenEmpty: widget.integratedMacChrome,
                            english: widget.english,
                            busy: busy,
                            scope: outbox.scope,
                            retryableRequestIds: fresh && outbox.ready
                                ? Set.of(outbox.retryable)
                                : const {},
                            notice: outboxNotice,
                            onRefresh: () => unawaited(refresh()),
                            onRetry: retryRestored,
                          ),
                        ),
                      Expanded(
                        key: const ValueKey('workbench-content'),
                        child: AxisWorkbench(
                          integratedMacChrome: widget.integratedMacChrome,
                          localModelStatus:
                              localModels.bound ||
                                  (widget.integratedMacChrome &&
                                      !candidateConnection)
                              ? localModels
                              : null,
                          onLocalProjectPreview: localProjectPreviewAvailable
                              ? openLocalProjectPreview
                              : null,
                          onModelPreferences:
                              widget.integratedMacChrome && !candidateConnection
                              ? () => openPreferences(models: true)
                              : null,
                          data: workbench!,
                          mutationsAllowed: newWorkspaceAllowed,
                          candidateMode: candidateConnection,
                          candidateCanSend: candidateCanSend,
                          candidateState: candidateState?.state,
                          candidateSettledRequestId: candidateSettledRequestId,
                          showDeveloperTools: !candidateConnection,
                          unconfirmedDecisionIds: unconfirmedDecisionIds,
                          english: widget.english,
                          fresh: fresh,
                          busy: busy,
                          admin: admin,
                          deviceName: (snapshot?['device']?['name'] ?? '')
                              .toString(),
                          host: address.text,
                          sequence: (snapshot?['sequence'] as int?) ?? 0,
                          noticeIsInformational:
                              message.isEmpty &&
                              unconfirmedDecisionIds.isEmpty &&
                              rememberedCredential &&
                              credentialNotice.startsWith('✓'),
                          notice: [
                            message,
                            credentialNotice,
                            if (unconfirmedDecisionIds.isNotEmpty)
                              tr(
                                '还有待核实审批，请先同步或查看恢复面板。',
                                'Unconfirmed approval: refresh or review recovery panel first.',
                              ),
                          ].where((s) => s.isNotEmpty).join('\n'),
                          historyScope: (
                            api: api,
                            runtime: api?.verifiedRuntimeId,
                            journal: api?.verifiedJournalId,
                            actor: snapshot?['device']?['id'],
                          ),
                          onLoadOlder: historySupported
                              ? loadOlderHistory
                              : null,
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
                          onRemoteDevices:
                              !candidateConnection &&
                                  Platform.isMacOS &&
                                  admin &&
                                  (api?.remoteAvailable ?? false)
                              ? () => unawaited(openRemoteDevices())
                              : null,
                          onExportConversation:
                              !candidateConnection &&
                                  conversationExportAvailable
                              ? () => unawaited(exportConversation())
                              : null,
                          onPreferences: openPreferences,
                          workspaceSettings: workspaceSettings,
                          approvalTile: actionTile,
                        ),
                      ),
                    ],
                  ),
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
