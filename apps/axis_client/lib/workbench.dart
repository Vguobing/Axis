import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform, mapEquals;
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'axis_api.dart';
import 'local_workbench_candidate.dart';
import 'local_model_status.dart';
import 'message_markup.dart';
import 'message_content.dart';
import 'provider_usage_presentation.dart';
import 'provider_usage_bar.dart';
import 'mutation_recovery.dart';
import 'text_input_shortcut_policy.dart';
import 'workspace_layout.dart';
import 'workspace_settings.dart';

typedef CreateProject = Future<MutationOutcome<String>> Function(
  String name,
  String key,
);
typedef CreateSession = Future<MutationOutcome<String>> Function(
  String project,
  String title,
  String key,
);
typedef SendMessage = Future<MutationOutcome<bool>> Function(
  String session,
  String body,
  String key,
);
typedef LoadOlderHistory = Future<AxisHistoryPage> Function(
  String session,
  int beforeSeq,
  int limit,
);
typedef DemoApproval = Future<MutationOutcome<bool>> Function(
  String session,
  String key,
);

typedef _MessageBinding = ({String session, String text, String key});
typedef _ApprovalBinding = ({String session, String key});
typedef _CreateBinding = ({
  String kind,
  String parent,
  String value,
  String key,
});

class AxisWorkbench extends StatefulWidget {
  const AxisWorkbench({
    super.key,
    required this.data,
    required this.english,
    required this.fresh,
    required this.busy,
    required this.admin,
    this.mutationsAllowed = true,
    this.candidateMode = false,
    this.candidateCanSend = false,
    this.candidateState,
    this.candidateSettledRequestId,
    this.integratedMacChrome = false,
    this.unconfirmedDecisionIds = const {},
    required this.deviceName,
    required this.host,
    required this.sequence,
    required this.notice,
    this.noticeIsInformational = false,
    required this.onSelect,
    this.onLoadOlder,
    this.historyScope,
    required this.onCreateProject,
    required this.onCreateSession,
    required this.onSend,
    required this.onRequestApproval,
    required this.onRefresh,
    required this.onDeveloper,
    this.showDeveloperTools = true,
    this.onRemoteDevices,
    this.onExportConversation,
    this.onPreferences,
    this.onRecoverHost,
    this.layoutStore,
    this.workspaceSettings,
    this.localModelStatus,
    this.onModelPreferences,
    this.onLocalProjectPreview,
    required this.approvalTile,
  });
  final Json data;
  final Set<String> unconfirmedDecisionIds;
  final bool english, fresh, busy, admin, mutationsAllowed;
  final bool candidateMode, candidateCanSend;
  final String? candidateState, candidateSettledRequestId;
  // True only when AppKit exposes the native traffic-light controls over
  // Flutter content rather than reserving a separate title bar.
  final bool integratedMacChrome;
  final String deviceName, host, notice;
  final bool noticeIsInformational;
  final int sequence;
  final ValueChanged<String> onSelect;
  // Explicit local-only capability. A changed connection object invalidates
  // every cached page, even if the same session ID appears on a new host.
  final LoadOlderHistory? onLoadOlder;
  final Object? historyScope;
  final CreateProject onCreateProject;
  final CreateSession onCreateSession;
  final SendMessage onSend;
  final DemoApproval onRequestApproval;
  final VoidCallback onRefresh, onDeveloper;
  final bool showDeveloperTools;
  final VoidCallback? onPreferences,
      onRecoverHost,
      onRemoteDevices,
      onExportConversation;
  final WorkspaceLayoutStore? layoutStore;
  final WorkspaceSettingsController? workspaceSettings;
  final LocalModelStatusController? localModelStatus;
  final VoidCallback? onModelPreferences;
  final VoidCallback? onLocalProjectPreview;
  final Widget Function(Json) approvalTile;
  @override
  State<AxisWorkbench> createState() => _AxisWorkbenchState();
}

class _AxisWorkbenchState extends State<AxisWorkbench> {
  final composer = TextEditingController();
  final composerFocus = FocusNode();
  final searchController = TextEditingController();
  final searchFocus = FocusNode();
  final messageScroll = ScrollController();
  final _projectNavScroll = ScrollController();
  final _sessionNavScroll = ScrollController();
  // Only this small overlay rebuilds when a reader moves away from the end.
  // The binding keeps a previous conversation's scroll state out of a new one.
  final _latestPosition =
      ValueNotifier<({String? session, Object? scope, bool away})?>(null);
  bool _latestPositionScheduled = false;
  int _latestJumpGeneration = 0;
  final _layoutPages = PageStorageBucket();
  WorkspaceLayout _layout = WorkspaceLayout.defaults;
  late final WorkspaceLayoutStore? _layoutStore = _workspaceStore();

  WorkspaceLayoutStore? _workspaceStore() {
    final store =
        widget.layoutStore ??
        (defaultTargetPlatform == TargetPlatform.macOS
            ? const NativeWorkspaceLayoutStore()
            : null);
    return store == null ? null : serializedWorkspaceLayoutStore(store);
  }

  double _settingsWidth = 0;
  bool _focusMode = false;
  WorkspaceSettingsSnapshot _settingsSnapshot() {
    final desktop = _settingsWidth >= WorkspaceLayout.desktopBreakpoint;
    final wide = _settingsWidth >= WorkspaceLayout.wideBreakpoint;
    final unlocked = !localBusy && !locked && !widget.busy;
    return (
      scope: (
        host: widget.host,
        device: widget.deviceName,
        history: widget.historyScope,
      ),
      layoutAvailable: desktop || widget.integratedMacChrome,
      sidebarsAvailable: desktop,
      projectsVisible: leftOpen,
      approvalsVisible: wide ? rightOpen : tab == 2,
      focusActive: _focusMode,
      layoutStorageFailed: _layoutStorageFailed,
      devicesVisible: widget.onRemoteDevices != null,
      devicesEnabled:
          unlocked &&
          widget.fresh &&
          widget.admin &&
          widget.onRemoteDevices != null,
      developerVisible: widget.showDeveloperTools,
      developerEnabled: unlocked && widget.showDeveloperTools,
    );
  }

  void _attachWorkspaceSettings() => widget.workspaceSettings?.attach(
    this,
    _settingsSnapshot,
    _applyLayoutSetting,
    _openSettingsDestination,
  );
  void _applyLayoutSetting(WorkspaceLayoutSetting action) {
    if (!mounted) return;
    final state = _settingsSnapshot();
    if (!state.layoutAvailable) return;
    switch (action) {
      case WorkspaceLayoutSetting.projects:
        if (state.sidebarsAvailable) _toggleLeft();
      case WorkspaceLayoutSetting.approvals:
        if (state.sidebarsAvailable) {
          _toggleRight(_settingsWidth >= WorkspaceLayout.wideBreakpoint);
        }
      case WorkspaceLayoutSetting.focus:
        _chooseLayoutAction(_WorkspaceLayoutAction.focus);
      case WorkspaceLayoutSetting.reset:
        _chooseLayoutAction(_WorkspaceLayoutAction.reset);
    }
  }

  void _openSettingsDestination(WorkspaceSettingsDestination destination) {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final state = _settingsSnapshot();
    switch (destination) {
      case WorkspaceSettingsDestination.devices:
        if (state.devicesEnabled) widget.onRemoteDevices?.call();
      case WorkspaceSettingsDestination.developer:
        if (state.developerEnabled) widget.onDeveloper();
    }
  }

  int? _focusReturnTab;
  int _layoutGeneration = 0;
  int _saveGeneration = 0;
  bool _layoutStorageFailed = false;
  // First-use policy is deliberately ephemeral. A user action or a slow
  // startup ends the one opportunity to adapt before the reader is engaged.
  bool _firstUseEngaged = false, _firstUseWindowExpired = false;
  bool _absentLayoutEvidence = false, _adaptiveInspectorCollapsed = false;
  Timer? _firstUseWindow;
  WorkspaceLayout? _resizeStart;
  bool get leftOpen => _layout.leftOpen && !_focusMode;
  // An explicitly opened compact review belongs to the active workspace view,
  // not the persisted wide-window visibility preference. When the window grows,
  // carry that review into the right inspector and keep the chat available.
  bool get _compactReviewIntent => widget.integratedMacChrome && tab == 2;
  bool get rightOpen =>
      (_layout.rightOpen || _compactReviewIntent) && !_focusMode;
  WorkspaceLayout _presentationLayout(WorkspaceLayout base) =>
      _compactReviewIntent && !base.rightOpen
      ? base.copyWith(rightOpen: true)
      : base;

  bool get _mayAdaptFirstUse =>
      widget.integratedMacChrome &&
      widget.admin &&
      !_firstUseEngaged &&
      !_firstUseWindowExpired &&
      !_focusMode &&
      _layoutGeneration == 0 &&
      !composerFocus.hasFocus &&
      !searchFocus.hasFocus;

  void _markFirstUseEngaged() {
    _firstUseEngaged = true;
    _absentLayoutEvidence = false;
    _firstUseWindow?.cancel();
  }

  void _markEditorFocus() {
    if (composerFocus.hasFocus || searchFocus.hasFocus) _markFirstUseEngaged();
  }

  // Every relevant pending count must be authoritative and nonnegative.
  // A missing list/count, duplicate/malformed session, unknown action state,
  // stale snapshot or retained local mutation never establishes absence.
  bool _verifiedNoPendingApproval() {
    if (!widget.fresh ||
        widget.busy ||
        localBusy ||
        locked ||
        !widget.mutationsAllowed ||
        widget.unconfirmedDecisionIds.isNotEmpty) {
      return false;
    }
    final rows = widget.data['sessions'], records = widget.data['actions'];
    if (rows is! List || records is! List) return false;
    final ids = <String>{};
    for (final row in rows) {
      if (row is! Json ||
          row['id'] is! String ||
          (row['id'] as String).isEmpty ||
          !ids.add(row['id'] as String) ||
          row['projectId'] is! String ||
          row['pendingCount'] is! int ||
          row['pendingCount'] != 0) {
        return false;
      }
    }
    final current = widget.data['selectedSessionId'];
    if (current != null &&
        (current is! String || !ids.contains(current) || !showConversation)) {
      return false;
    }
    if (current == null && records.isNotEmpty) return false;
    for (final action in records) {
      if (action is! Json ||
          action['id'] is! String ||
          action['sessionId'] != current ||
          !{'succeeded', 'rejected'}.contains(action['status'])) {
        return false;
      }
    }
    return true;
  }

  void _considerAdaptiveInspector() {
    if (!_mayAdaptFirstUse) {
      _absentLayoutEvidence = false;
      return;
    }
    // During connect, verified workbench data can precede outbox readiness.
    // Wait only inside the brief initial decision window, never indefinitely.
    if (_absentLayoutEvidence && !widget.busy && !localBusy) {
      _absentLayoutEvidence = false;
      if (_verifiedNoPendingApproval()) {
        setState(() {
          _layout = _layout.copyWith(rightOpen: false);
          _adaptiveInspectorCollapsed = true;
        });
      } else {
        _firstUseWindowExpired = true;
        _firstUseWindow?.cancel();
      }
      return;
    }
    // If a real pending action arrives before the initial surface is engaged,
    // reveal once. Later changes only update the reachable approval badge;
    // never interrupt typing, reading, navigation or a saved/explicit layout.
    if (_adaptiveInspectorCollapsed &&
        widget.fresh &&
        !widget.busy &&
        !localBusy &&
        !locked &&
        showConversation &&
        actions.any(
          (a) => a['status'] == 'pending' && a['sessionId'] == selected,
        )) {
      setState(() {
        _layout = _layout.copyWith(rightOpen: true);
        _adaptiveInspectorCollapsed = false;
      });
    }
  }

  Future<void> _loadWorkspaceLayout() async {
    final store = _layoutStore;
    if (store == null) {
      _firstUseWindow?.cancel();
      return;
    }
    final generation = _layoutGeneration;
    try {
      final evidence = await readWorkspaceLayoutEvidence(store);
      if (!mounted || generation != _layoutGeneration) return;
      switch (evidence.state) {
        case WorkspaceLayoutReadState.saved:
          _firstUseWindowExpired = true;
          _firstUseWindow?.cancel();
          setState(() => _layout = evidence.layout!);
          break;
        case WorkspaceLayoutReadState.absent:
          _absentLayoutEvidence = true;
          _considerAdaptiveInspector();
          break;
        case WorkspaceLayoutReadState.unavailable:
          _firstUseWindowExpired = true;
          _firstUseWindow?.cancel();
          setState(() => _layoutStorageFailed = true);
          break;
      }
    } catch (_) {
      // Presentation preferences must never block the workbench.
      if (mounted && generation == _layoutGeneration) {
        setState(() => _layoutStorageFailed = true);
      }
    }
  }

  void _saveWorkspaceLayout() {
    final store = _layoutStore;
    if (store == null) return;
    final value = _layout;
    final generation = ++_saveGeneration;
    // The store shares a serial queue across widget lifetimes. Enqueue now
    // so a remounted workbench cannot load before an old State's pending save.
    unawaited(_observeLayoutSave(store, value, generation));
  }

  Future<void> _observeLayoutSave(
    WorkspaceLayoutStore store,
    WorkspaceLayout value,
    int generation,
  ) async {
    var failed = false;
    try {
      await store.save(value);
    } catch (_) {
      failed = true;
    }
    if (mounted &&
        generation == _saveGeneration &&
        failed != _layoutStorageFailed) {
      setState(() => _layoutStorageFailed = failed);
    }
  }

  void _changeWorkspaceLayout(
    WorkspaceLayout next, {
    bool exitFocus = false,
    int? nextTab,
  }) {
    _markFirstUseEngaged();
    _adaptiveInspectorCollapsed = false;
    _layoutGeneration++;
    final changed = next != _layout;
    setState(() {
      _layout = next;
      if (exitFocus) {
        _focusMode = false;
        _focusReturnTab = null;
      }
      if (nextTab != null) tab = nextTab;
    });
    if (changed) _saveWorkspaceLayout();
  }

  void _toggleLeft() => _changeWorkspaceLayout(
    _layout.copyWith(leftOpen: !leftOpen),
    exitFocus: _focusMode,
  );

  void _toggleRight(bool wide) {
    _markFirstUseEngaged();
    if (wide) {
      _changeWorkspaceLayout(
        _layout.copyWith(rightOpen: !rightOpen),
        exitFocus: _focusMode,
        // Closing a review carried from a compact window also dismisses its
        // transient intent. Later shrinking must not resurrect a closed view.
        nextTab: _compactReviewIntent ? 1 : null,
      );
    } else {
      if (_focusMode) {
        setState(() {
          _focusMode = false;
          _focusReturnTab = null;
          tab = 2;
        });
      } else {
        selectTab(tab == 2 ? 1 : 2);
      }
    }
  }

  void _chooseLayoutAction(_WorkspaceLayoutAction action) {
    _markFirstUseEngaged();
    switch (action) {
      case _WorkspaceLayoutAction.focus:
        // Transient focus must not prevent a late base preference load.
        // Its open/width settings can apply quietly behind the hidden panels.
        setState(() {
          if (_focusMode) {
            _focusMode = false;
            tab = _focusReturnTab ?? 1;
            _focusReturnTab = null;
          } else {
            _focusReturnTab = tab;
            _focusMode = true;
            tab = 1;
          }
        });
      case _WorkspaceLayoutAction.reset:
        // Reset is an explicit user choice even if default widths are already
        // visible (e.g. a slow saved layout has not loaded yet).
        final changed = _layout != WorkspaceLayout.defaults;
        _changeWorkspaceLayout(
          WorkspaceLayout.defaults,
          exitFocus: true,
          nextTab: 1,
        );
        if (!changed) _saveWorkspaceLayout();
    }
  }

  void _beginResize() {
    _markFirstUseEngaged();
    _adaptiveInspectorCollapsed = false;
    _layoutGeneration++;
    _resizeStart = _layout;
  }

  void _resize(
    WorkspacePane pane,
    double delta,
    double viewportWidth, {
    bool save = false,
  }) {
    final geometry = _presentationLayout(_layout)
        .resolve(viewportWidth, focus: _focusMode);
    final next = _layout.resize(pane, delta, geometry);
    if (next == _layout) return;
    if (save) {
      _changeWorkspaceLayout(next);
    } else {
      _layoutGeneration++;
      setState(() => _layout = next);
    }
  }

  void _endResize({bool cancelled = false}) {
    final before = _resizeStart;
    _resizeStart = null;
    if (before == null || before == _layout) return;
    if (cancelled) {
      setState(() => _layout = before);
    } else {
      _saveWorkspaceLayout();
    }
  }

  void _resetPaneWidth(WorkspacePane pane) {
    final next = pane == WorkspacePane.projects
        ? _layout.copyWith(leftWidth: WorkspaceLayout.defaults.leftWidth)
        : _layout.copyWith(rightWidth: WorkspaceLayout.defaults.rightWidth);
    _changeWorkspaceLayout(next);
  }

  bool projectsExpanded = true;
  bool conversationsExpanded = true;
  bool pendingInspectorOnly = false;
  ({String session, Object? scope})? _exportMenuBinding;
  ColorScheme get colors => Theme.of(context).colorScheme;
  TextTheme get type => Theme.of(context).textTheme;
  // One continuous workspace shell; the conversation remains the lightest
  // (light mode) or darkest (dark mode) reading canvas. Both auxiliary panels
  // share the same neutral tone as the native chrome.
  Color get chromeSurface =>
      Color.lerp(colors.surfaceContainerLow, colors.surfaceContainer, 0.55)!;
  double chatGutter(bool desktop, bool compact) =>
      compact ? 10 : (desktop ? 24 : 17);
  String get query => searchController.text.trim().toLowerCase();
  // An authoritative terminal action can coexist with an unconfirmed local
  // decision receipt. Keep that exact action discoverable for safe recovery.
  bool _decisionUnconfirmed(Json action) =>
      widget.unconfirmedDecisionIds.contains(action['id']);
  bool _needsAttention(Json action) =>
      action['status'] == 'pending' || _decisionUnconfirmed(action);
  int get pendingCount =>
      showConversation ? actions.where(_needsAttention).length : 0;
  int _sessionPendingCount(Json session) =>
      (session['pendingCount'] is int && (session['pendingCount'] as int) >= 0
          ? session['pendingCount'] as int
          : 0) +
      (session['id'] == selected
          ? actions
                .where(
                  (a) => a['status'] != 'pending' && _decisionUnconfirmed(a),
                )
                .length
          : 0);
  int? _projectPendingSnapshot(String project) {
    final raw = widget.data['sessions'];
    if (raw is! List) return null;
    final ids = <String>{};
    var total = 0;
    for (final row in raw) {
      if (row is! Json ||
          row['id'] is! String ||
          !ids.add(row['id'] as String) ||
          row['projectId'] is! String) {
        return null;
      }
      if (row['projectId'] != project) continue;
      final count = row['pendingCount'];
      if (count is! int ||
          count < 0 ||
          count > AxisHistoryPage.maxSeq - total) {
        return null;
      }
      total += count;
    }
    return total;
  }

  bool get locked =>
      unsent != null || pendingApproval != null || pendingCreate != null;
  String get selectedProjectTitle {
    for (final p in projects) {
      if (p['id'] == chosenProject) return projectTitle(p);
    }
    return tr('项目', 'Project');
  }

  bool matches(String value) =>
      query.isEmpty || value.toLowerCase().contains(query);

  List<Json> _matchingSearchSessions() {
    final byId = {for (final p in projects) p['id']: p};
    return sessions.where((s) {
      final p = byId[s['projectId']];
      return p != null &&
          (matches(projectTitle(p)) || matches(sessionTitle(s)));
    }).toList();
  }

  Json? get _uniqueSearchSession {
    if (defaultTargetPlatform != TargetPlatform.macOS ||
        query.isEmpty ||
        !can ||
        locked) {
      return null;
    }
    final results = _matchingSearchSessions();
    return results.length == 1 ? results.single : null;
  }

  void clearSearch({bool keepFocus = false}) {
    searchController.clear();
    if (keepFocus) searchFocus.requestFocus();
    setState(() {});
  }

  static const _nativeWorkspaceSearch = MethodChannel('axis/workspace-search');
  static _AxisWorkbenchState? _nativeSearchOwner;

  // There is one active macOS workbench per engine. The explicit native
  // Edit menu command reaches its existing action even if no Flutter child
  // owns keyboard focus. The owner check prevents a stale State's disposal
  // from removing the replacement workbench's handler.
  void _attachNativeSearch() {
    if (!widget.integratedMacChrome) return;
    _nativeSearchOwner = this;
    _nativeWorkspaceSearch.setMethodCallHandler((call) async {
      if (_nativeSearchOwner != this ||
          !mounted ||
          !widget.integratedMacChrome ||
          call.method != 'focus' ||
          call.arguments != null ||
          ModalRoute.of(context)?.isCurrent != true) {
        return false;
      }
      final fieldValue = _workspaceEditorValue;
      final composition = fieldValue.composing;
      final pressed = HardwareKeyboard.instance.logicalKeysPressed;
      if ((composition.isValid && !composition.isCollapsed) ||
          pressed.contains(LogicalKeyboardKey.altGraph) ||
          pressed.contains(LogicalKeyboardKey.process)) {
        return false;
      }
      _markFirstUseEngaged();
      focusSearch();
      return true;
    });
  }

  void _detachNativeSearch() {
    if (_nativeSearchOwner != this) return;
    _nativeSearchOwner = null;
    _nativeWorkspaceSearch.setMethodCallHandler(null);
  }

  TextEditingValue get _workspaceEditorValue => composerFocus.hasFocus
      ? composer.value
      : searchFocus.hasFocus
      ? searchController.value
      : const TextEditingValue();

  void focusSearch() {
    _changeWorkspaceLayout(
      _layout.copyWith(leftOpen: true),
      exitFocus: true,
      nextTab: 0,
    );
    setState(() {
      projectsExpanded = true;
      conversationsExpanded = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          searchFocus.context != null) {
        searchFocus.requestFocus();
      }
    });
  }

  ScrollPosition? get _chatPosition =>
      messageScroll.positions.length == 1 ? messageScroll.position : null;

  void _scheduleLatestPosition() {
    if (!mounted || _latestPositionScheduled) return;
    _latestPositionScheduled = true;
    // ScrollMetricsNotification may arrive during layout, so update after
    // layout. Do not rebuild the composer or history slivers as we scroll.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _latestPositionScheduled = false;
      if (!mounted) return;
      final position = _chatPosition;
      final previous = _latestPosition.value;
      final previousAway =
          previous?.session == selected &&
          previous?.scope == widget.historyScope &&
          previous?.away == true;
      // A small hysteresis keeps the overlay steady around the threshold.
      final away =
          showConversation &&
          position != null &&
          position.hasContentDimensions &&
          position.maxScrollExtent > position.minScrollExtent &&
          position.extentAfter > (previousAway ? 48 : 112);
      _latestPosition.value = (
        session: selected,
        scope: widget.historyScope,
        away: away,
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _observeChatScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if ((notification is ScrollStartNotification &&
            notification.dragDetails != null) ||
        (notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle)) {
      // The reader takes over, including a mouse wheel or trackpad gesture.
      _markFirstUseEngaged();
      _latestJumpGeneration++;
    }
    _scheduleLatestPosition();
    return false;
  }

  void _jumpToLatest() {
    final position = _chatPosition;
    final session = selected, scope = widget.historyScope;
    if (!showConversation ||
        session == null ||
        position == null ||
        !position.hasContentDimensions) {
      return;
    }
    final generation = ++_latestJumpGeneration;
    bool current() =>
        mounted &&
        _latestJumpGeneration == generation &&
        selected == session &&
        widget.historyScope == scope &&
        showConversation &&
        identical(_chatPosition, position);
    void step(int remaining) {
      if (!current() || !position.hasContentDimensions) return;
      if (position.extentAfter <= 1) {
        _scheduleLatestPosition();
        return;
      }
      position.jumpTo(position.maxScrollExtent);
      _scheduleLatestPosition();
      // A lazy list with variable row heights may revise its end after the
      // jump. Allow a few layout frames, never a delayed network request.
      // A new session, new position, or user gesture cancels remaining steps.
      if (remaining > 0) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => step(remaining - 1),
        );
        WidgetsBinding.instance.ensureVisualUpdate();
      }
    }

    step(4);
  }

  void followLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !messageScroll.hasClients) return;
      messageScroll.jumpTo(messageScroll.position.maxScrollExtent);
    });
  }

  void followLatestAfterSend() {
    // Lazy variable-height rows and the disappearing iOS keyboard can revise
    // maxScrollExtent over several layouts. Try a small bounded sequence on
    // the same session (never replay a network action).
    final session = selected;
    for (final delay in [
      Duration.zero,
      const Duration(milliseconds: 90),
      const Duration(milliseconds: 270),
    ]) {
      unawaited(
        Future<void>.delayed(delay, () {
          if (mounted &&
              selected == session &&
              (tab != 2 ||
                  (widget.integratedMacChrome &&
                      _settingsWidth >= WorkspaceLayout.wideBreakpoint))) {
            followLatest();
          }
        }),
      );
    }
  }

  void selectTab(int value) {
    setState(() => tab = value);
  }

  String? projectId;
  int tab = 1;
  String? draftSession;
  final drafts = <String, String>{};
  PendingMutation<_MessageBinding>? unsent;
  bool _composerReadOnly = false;
  bool _composerSendActive = false;
  PendingMutation<_ApprovalBinding>? pendingApproval;
  PendingMutation<_CreateBinding>? pendingCreate;
  final nameDrafts = <({String kind, String parent}), String>{};
  String? get boundSession =>
      unsent?.binding.session ?? pendingApproval?.binding.session;
  bool get sessionBindingMatches =>
      boundSession == null || (boundSession == selected && showConversation);
  bool get priorUncertainty =>
      unsent?.wasUncertain == true ||
      pendingApproval?.wasUncertain == true ||
      pendingCreate?.wasUncertain == true;

  bool localBusy = false;
  String tr(String zh, String en) => widget.english ? en : zh;
  bool get can => widget.fresh && !widget.busy && !localBusy;
  bool get canMutate => can && widget.mutationsAllowed && !widget.candidateMode;
  bool get canSendMessage => widget.candidateMode
      ? can && widget.candidateCanSend && unsent == null
      : canMutate;
  bool messageBodyValid(String body) => widget.candidateMode
      ? candidatePromptValid(body)
      : body.isNotEmpty && body.length <= 2000;
  void settleCandidateMessage() {
    final request = unsent?.binding;
    if (!widget.candidateMode ||
        request == null ||
        request.key != widget.candidateSettledRequestId ||
        draftSession != request.session) {
      return;
    }
    if (composer.text.trim() == request.text) composer.clear();
    unsent = null;
    switchDraft();
  }

  bool get canExportConversation =>
      widget.onExportConversation != null &&
      can &&
      !locked &&
      selected != null &&
      showConversation;
  List<Json> get projects =>
      (widget.data['projects'] as List? ?? []).cast<Json>();
  List<Json> get sessions =>
      (widget.data['sessions'] as List? ?? []).cast<Json>();
  List<Json> get snapshotMessages =>
      (widget.data['messages'] as List? ?? []).cast<Json>();
  static const _historyCap = 500;
  List<Json>? _historyCache;
  int? _historyAnchor, _historySnapshotCount;
  int _historyGeneration = 0;
  bool _historyLoading = false, _historyExhausted = false;
  bool _historyUnavailable = false;
  String? _historyError;
  bool get historyEnabled => widget.onLoadOlder != null;
  List<Json> get messages => _historyCache ?? snapshotMessages;
  int get messageCount => selectedSession?['messageCount'] as int? ?? 0;
  bool get olderAvailable =>
      historyEnabled &&
      !_historyUnavailable &&
      !_historyExhausted &&
      messages.isNotEmpty &&
      messageCount > messages.length &&
      messages.length < _historyCap;
  void _clearHistory() {
    _historyGeneration++;
    _historyCache = null;
    _historyAnchor = null;
    _historySnapshotCount = null;
    _historyLoading = false;
    _historyExhausted = false;
    _historyUnavailable = false;
    _historyError = null;
  }

  // Snapshots are still authoritative. Preserve the immutable, contiguous
  // suffix and any explicitly loaded older records. If a polling jump has no
  // overlap, do not stitch two windows together and hide a missing middle.
  void _mergeHistorySnapshot() {
    final prior = _historyCache;
    if (prior == null || selected == null) return;
    try {
      final next = AxisHistoryPage.validateMessages(
        snapshotMessages,
        selected!,
        100,
      );
      if (next.isEmpty || messageCount < prior.length) {
        throw const FormatException('History changed');
      }
      final bySeq = <int, Json>{for (final m in prior) m['seq'] as int: m};
      final byId = <String, int>{
        for (final m in prior) m['id'] as String: m['seq'] as int,
      };
      var overlap = false;
      for (final m in next) {
        final seq = m['seq'] as int, id = m['id'] as String;
        if (bySeq.containsKey(seq)) {
          if (!mapEquals(bySeq[seq], m)) {
            throw const FormatException('History changed');
          }
          overlap = true;
        } else {
          if (byId.containsKey(id) || seq <= (prior.last['seq'] as int)) {
            throw const FormatException('History changed');
          }
          bySeq[seq] = m;
          byId[id] = seq;
        }
      }
      if (!overlap ||
          bySeq.length > _historyCap ||
          _historySnapshotCount == null ||
          messageCount - _historySnapshotCount! !=
              bySeq.length - prior.length) {
        throw const FormatException('History changed');
      }
      _historySnapshotCount = messageCount;
      _historyCache = bySeq.values.toList()
        ..sort((a, b) => (a['seq'] as int).compareTo(b['seq'] as int));
    } catch (_) {
      _clearHistory();
      _historyError = 'changed';
    }
  }

  Future<void> _loadOlder() async {
    final session = selected;
    final callback = widget.onLoadOlder;
    if (!olderAvailable ||
        !widget.fresh ||
        widget.busy ||
        _historyLoading ||
        callback == null ||
        session == null ||
        !showConversation) {
      return;
    }
    final generation = _historyGeneration;
    final scope = widget.historyScope;
    bool current() =>
        mounted &&
        generation == _historyGeneration &&
        selected == session &&
        widget.historyScope == scope &&
        widget.fresh &&
        historyEnabled &&
        showConversation;

    // Cache the currently displayed snapshot first, so a new poll while the
    // older request is running cannot drop the page boundary or create a gap.
    int cursor, limit;
    try {
      final existing =
          _historyCache ??
          AxisHistoryPage.validateMessages(snapshotMessages, session, 100);
      cursor = existing.first['seq'] as int;
      limit = (_historyCap - existing.length).clamp(1, 50).toInt();
      setState(() {
        _historyCache = existing;
        _historyAnchor ??= cursor;
        _historySnapshotCount ??= messageCount;
        _historyLoading = true;
        _historyError = null;
      });
    } catch (_) {
      if (mounted) setState(() => _historyError = 'failed');
      return;
    }
    try {
      final page = await callback(session, cursor, limit);
      if (!current()) return;
      final prior = _historyCache!;
      // Even test callbacks must return a page for this request; a late
      // page never belongs to a different session/cursor.
      if (page.sessionId != session ||
          page.messages.length > limit ||
          (prior.first['seq'] as int) != cursor ||
          prior.length + page.messages.length > _historyCap) {
        throw const FormatException('History binding changed');
      }
      final ids = {for (final m in prior) m['id']};
      for (final m in page.messages) {
        if (m['sessionId'] != session ||
            (m['seq'] as int) >= cursor ||
            !ids.add(m['id'])) {
          throw const FormatException('History overlap');
        }
      }
      setState(() {
        _historyCache = [...page.messages, ...prior];
        _historyExhausted = !page.hasMore;
      });
    } catch (e) {
      if (current()) {
        setState(() {
          if (e is AxisApiError &&
              (e.status == 404 && e.code != 'session_not_found')) {
            _historyUnavailable = true;
            _historyError = 'unavailable';
          } else if (e is AxisApiError && e.code == 'history_scope_changed') {
            _historyError = 'changed';
          } else {
            _historyError = 'failed';
          }
        });
      }
    } finally {
      if (mounted &&
          generation == _historyGeneration &&
          widget.historyScope == scope &&
          selected == session) {
        setState(() => _historyLoading = false);
      }
    }
  }

  List<Json> get actions =>
      (widget.data['actions'] as List? ?? []).cast<Json>();
  String? get selected => widget.data['selectedSessionId'] as String?;
  Json? get selectedSession {
    for (final s in sessions) {
      if (s['id'] == selected) return s;
    }
    return null;
  }

  String? get chosenProject =>
      projectId ??
      selectedSession?['projectId'] as String? ??
      (projects.isEmpty ? null : projects.first['id'] as String);
  List<Json> get projectSessions =>
      sessions.where((s) => s['projectId'] == chosenProject).toList();
  bool get showConversation =>
      selectedSession != null && selectedSession!['projectId'] == chosenProject;
  String projectTitle(Json p) =>
      p['id'] == 'axis-demo' && p['name'] == 'Axis · 本地演练'
      ? tr('Axis 工作区', 'Axis workspace')
      : p['name'].toString();
  // The current host seeds one immutable default session in axis-demo. Never
  // alias a user-created matching name, duplicate, or arbitrary project.
  String sessionTitle(Json s) =>
      s['projectId'] == 'axis-demo' &&
          s['title'] == '第一条演练会话' &&
          sessions
                  .where(
                    (row) =>
                        row['projectId'] == 'axis-demo' &&
                        row['title'] == '第一条演练会话',
                  )
                  .length ==
              1
      ? tr('第一条会话', 'First conversation')
      : s['title'].toString();
  @override
  void initState() {
    super.initState();
    _attachWorkspaceSettings();
    _attachNativeSearch();
    draftSession = selected;
    messageScroll.addListener(_scheduleLatestPosition);
    if (widget.integratedMacChrome) {
      _firstUseWindow = Timer(const Duration(milliseconds: 500), () {
        _firstUseWindowExpired = true;
        _absentLayoutEvidence = false;
      });
      composerFocus.addListener(_markEditorFocus);
      searchFocus.addListener(_markEditorFocus);
    }
    unawaited(_loadWorkspaceLayout());
    followLatest();
  }

  @override
  void didUpdateWidget(covariant AxisWorkbench oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.integratedMacChrome != widget.integratedMacChrome) {
      if (widget.integratedMacChrome) {
        _attachNativeSearch();
      } else {
        _detachNativeSearch();
      }
    }
    settleCandidateMessage();
    if (oldWidget.workspaceSettings != widget.workspaceSettings) {
      oldWidget.workspaceSettings?.detach(this);
      _attachWorkspaceSettings();
    }
    final changedSession =
        widget.data['selectedSessionId'] != oldWidget.data['selectedSessionId'];
    final oldMessages = (oldWidget.data['messages'] as List? ?? []);
    final changedScope =
        widget.historyScope != oldWidget.historyScope ||
        historyEnabled != (oldWidget.onLoadOlder != null);
    if (changedSession || changedScope) _latestJumpGeneration++;
    if (changedSession || changedScope || !widget.fresh) {
      _clearHistory();
    } else {
      _mergeHistorySnapshot();
    }
    final latest = snapshotMessages;
    final changedMessages =
        latest.isNotEmpty &&
        (oldMessages.isEmpty || oldMessages.last['id'] != latest.last['id']);
    final nearEnd =
        !messageScroll.hasClients ||
        !messageScroll.position.hasContentDimensions ||
        messageScroll.position.extentAfter < 100;
    if (changedSession || changedScope || (changedMessages && nearEnd)) {
      followLatest();
    }
    if (changedSession) {
      pendingInspectorOnly = false;
      if (unsent == null) switchDraft();
    }
    _scheduleLatestPosition();
    _considerAdaptiveInspector();
  }

  void switchDraft() {
    if (draftSession == selected) return;
    if (draftSession != null) drafts[draftSession!] = composer.text;
    composerFocus.unfocus();
    composer.text = drafts[selected] ?? "";
    draftSession = selected;
  }

  // Do not silently rebind a pending send/approval to a newly selected
  // conversation. This is the only navigation allowed while that request
  // is retained, and it goes back to the exact original session.
  void returnToBoundSession() {
    if (!can || boundSession == null || sessionBindingMatches) return;
    final matches = sessions.where((s) => s['id'] == boundSession);
    if (matches.isEmpty) return;
    final session = matches.first;
    setState(() {
      projectId = session['projectId'] as String;
      tab = 1;
    });
    widget.onSelect(session['id'] as String);
  }

  @override
  void dispose() {
    _detachNativeSearch();
    widget.workspaceSettings?.detach(this);
    _firstUseWindow?.cancel();
    composerFocus.removeListener(_markEditorFocus);
    searchFocus.removeListener(_markEditorFocus);
    composer.dispose();
    composerFocus.dispose();
    searchController.dispose();
    searchFocus.dispose();
    _latestJumpGeneration++;
    messageScroll.removeListener(_scheduleLatestPosition);
    messageScroll.dispose();
    _projectNavScroll.dispose();
    _sessionNavScroll.dispose();
    _latestPosition.dispose();
    super.dispose();
  }

  void chooseProject(String id) {
    if (!can ||
        unsent != null ||
        pendingApproval != null ||
        pendingCreate != null) {
      return;
    }
    setState(() {
      if (id != chosenProject) _clearHistory();
      projectId = id;
    });
    final matching = sessions.where((s) => s['projectId'] == id).toList();
    if (matching.isEmpty) return;
    // Search can match a descendant instead of the project name. Never
    // open a nonmatching first conversation in that case.
    final projectMatches = projects.any(
      (p) => p['id'] == id && matches(projectTitle(p)),
    );
    final target = query.isEmpty || projectMatches
        ? matching.first
        : matching.where((s) => matches(sessionTitle(s))).firstOrNull;
    if (target != null) widget.onSelect(target['id'] as String);
  }

  void chooseSession(Json s) {
    if (!can ||
        unsent != null ||
        pendingApproval != null ||
        pendingCreate != null) {
      return;
    }
    setState(() {
      if (s['id'] != selected) _clearHistory();
      projectId = s['projectId'] as String;
      tab = 1;
    });
    widget.onSelect(s['id'] as String);
  }

  Future<String?> askName(String heading, String hint, String initialValue) =>
      showDialog<String>(
        context: context,
        builder: (_) => _NameDialog(
          title: heading,
          hint: hint,
          english: widget.english,
          initialValue: initialValue,
        ),
      );

  Future<void> create(String kind) async {
    if (!canMutate ||
        !widget.admin ||
        unsent != null ||
        pendingApproval != null) {
      return;
    }
    var pending = pendingCreate;
    if (pending != null && pending.binding.kind != kind) return;
    if (pending == null) {
      final parent = kind == 'project' ? '' : chosenProject;
      if (parent == null) return;
      final draftKey = (kind: kind, parent: parent);
      final value = await askName(
        kind == 'project'
            ? tr('新建项目', 'New project')
            : tr('新建会话', 'New conversation'),
        kind == 'project'
            ? tr('例如：我的开发练习', 'e.g. My coding practice')
            : tr('例如：检查项目结构', 'e.g. Review project structure'),
        nameDrafts[draftKey] ?? '',
      );
      if (!mounted || value == null || value.isEmpty) return;
      // Preserve the submitted draft on a transient or definitive failure.
      // It belongs to the original kind/parent even if that selection moved.
      nameDrafts[draftKey] = value;
      if (!canMutate) return;
      pending = PendingMutation((
        kind: kind,
        parent: parent,
        value: value,
        key: newDecisionId(),
      ));
    }
    final attempt = pending;
    final request = attempt.binding;
    setState(() {
      pendingCreate = attempt;
      localBusy = true;
    });
    try {
      final outcome = await mutationAttempt<String>(
        () => kind == 'project'
            ? widget.onCreateProject(request.value, request.key)
            : widget.onCreateSession(
                request.parent,
                request.value,
                request.key,
              ),
      );
      if (!mounted) return;
      if (outcome.isConfirmed &&
          outcome.value != null &&
          outcome.value!.isNotEmpty) {
        final id = outcome.value!;
        nameDrafts.remove((kind: request.kind, parent: request.parent));
        searchFocus.unfocus();
        searchController.clear();
        setState(() {
          pendingCreate = null;
          projectId = kind == 'project' ? id : request.parent;
          tab = kind == 'project' ? 0 : 1;
        });
      } else {
        // A malformed "confirmed" value isn't evidence of a valid create.
        setState(
          () => pendingCreate = attempt.resolve(
            outcome.isConfirmed
                ? const MutationOutcome<String>.unknown()
                : outcome,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => localBusy = false);
    }
  }

  Future<void> sendCandidate() async {
    if (!canSendMessage ||
        !showConversation ||
        !sessionBindingMatches ||
        pendingApproval != null ||
        pendingCreate != null ||
        unsent != null) {
      return;
    }
    final body = composer.text.trim();
    if (!messageBodyValid(body)) return;
    final request = (session: selected!, text: body, key: newDecisionId());
    final attempt = PendingMutation(request);
    setState(() {
      unsent = attempt;
      localBusy = true;
      draftSession = request.session;
    });
    // Candidate must not toggle native readOnly/focus semantics. Keep the
    // editor stable and freeze submitted body through its input formatter.
    final outcome = await mutationAttempt<bool>(
      () => widget.onSend(request.session, request.text, request.key),
    );
    if (!mounted) return;
    setState(() {
      if (outcome.isConfirmed && outcome.value == true) {
        if (composer.text.trim() == request.text) composer.clear();
        unsent = null;
        switchDraft();
      } else if (unsent?.binding.key == request.key) {
        unsent = attempt.resolve(outcome);
      }
      localBusy = false;
    });
    if (selected == request.session) followLatestAfterSend();
  }

  Future<void> send() async {
    if (widget.candidateMode) {
      await sendCandidate();
      return;
    }
    if (!canMutate ||
        !showConversation ||
        !sessionBindingMatches ||
        pendingApproval != null ||
        pendingCreate != null) {
      return;
    }
    final sid = selected!;
    final previous = unsent;
    var pending = previous;
    if (pending == null) {
      final body = composer.text.trim();
      if (body.isEmpty || body.length > 2000) return;
      pending = PendingMutation((
        session: sid,
        text: body,
        key: newDecisionId(),
      ));
    }
    final attempt = pending;
    final request = attempt.binding;
    if (request.session != sid) return;
    // Freeze the request immediately, but let the focused editable field
    // finish losing focus before changing its native editable semantics.
    composerFocus.canRequestFocus = false;
    composerFocus.unfocus();
    setState(() {
      unsent = attempt;
      localBusy = true;
      _composerSendActive = true;
      draftSession = request.session;
    });
    try {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      if (!widget.fresh ||
          widget.busy ||
          !widget.mutationsAllowed ||
          !sessionBindingMatches ||
          (previous == null && composer.text.trim() != request.text)) {
        // Nothing was dispatched. Retain a previously uncertain request;
        // otherwise preserve any final platform input instead of sending it.
        setState(() => unsent = previous);
        if (previous == null) switchDraft();
        return;
      }
      setState(() => _composerReadOnly = true);
      final outcome = await mutationAttempt<bool>(
        () => widget.onSend(request.session, request.text, request.key),
      );
      if (!mounted) return;
      if (outcome.isConfirmed && outcome.value == true) {
        // Release read-only semantics while focus stays blocked and while
        // the original request still owns the draft. Clear only afterward.
        setState(() => _composerReadOnly = false);
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
        if (draftSession == request.session &&
            composer.text.trim() == request.text) {
          composer.clear();
        }
        setState(() => unsent = null);
        switchDraft();
        if (selected == request.session) followLatestAfterSend();
      } else {
        final retained = attempt.resolve(
          outcome.isConfirmed ? const MutationOutcome<bool>.unknown() : outcome,
        );
        if (retained == null) {
          setState(() => _composerReadOnly = false);
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted) return;
        }
        setState(() => unsent = retained);
        if (retained == null) switchDraft();
      }
    } finally {
      if (mounted) {
        setState(() {
          localBusy = false;
          _composerSendActive = false;
        });
      }
    }
  }

  Future<void> createApproval() async {
    if (!canMutate ||
        !showConversation ||
        !sessionBindingMatches ||
        !widget.admin ||
        unsent != null ||
        pendingCreate != null) {
      return;
    }
    final sid = selected!;
    final attempt =
        pendingApproval ??
        PendingMutation<_ApprovalBinding>((session: sid, key: newDecisionId()));
    final request = attempt.binding;
    if (request.session != sid) return;
    setState(() {
      pendingApproval = attempt;
      localBusy = true;
    });
    try {
      final outcome = await mutationAttempt<bool>(
        () => widget.onRequestApproval(request.session, request.key),
      );
      if (mounted) {
        setState(() {
          pendingApproval = attempt.resolve(
            outcome.isConfirmed && outcome.value != true
                ? const MutationOutcome<bool>.unknown()
                : outcome,
          );
        });
        if (outcome.isConfirmed && outcome.value == true) {
          _changeWorkspaceLayout(
            _layout.copyWith(rightOpen: true),
            exitFocus: true,
          );
        }
      }
    } finally {
      if (mounted) setState(() => localBusy = false);
    }
  }

  // Small, real toolbar controls. Desktop keeps the editor-like density;
  // touch layouts retain a full target for the same operations.
  Widget compactIcon({
    Key? key,
    required IconData icon,
    required String tooltip,
    required VoidCallback? action,
    required bool desktop,
    Color? color,
    double iconSize = 17,
  }) => IconButton(
    key: key,
    tooltip: tooltip,
    onPressed: action,
    icon: Icon(icon, size: iconSize),
    color: color,
    padding: EdgeInsets.zero,
    constraints: BoxConstraints.tightFor(
      width: desktop ? 32 : 44,
      height: desktop ? 32 : 44,
    ),
    style: IconButton.styleFrom(
      fixedSize: Size.square(desktop ? 32 : 44),
      minimumSize: Size.square(desktop ? 32 : 44),
      padding: EdgeInsets.zero,
      tapTargetSize: desktop
          ? MaterialTapTargetSize.shrinkWrap
          : MaterialTapTargetSize.padded,
    ),
  );

  ButtonStyle compactTextStyle({required bool desktop}) => TextButton.styleFrom(
    minimumSize: Size(0, desktop ? 30 : 42),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    tapTargetSize: desktop
        ? MaterialTapTargetSize.shrinkWrap
        : MaterialTapTargetSize.padded,
  );

  Widget sectionTitle(
    String label,
    bool expanded,
    VoidCallback? toggle, {
    required bool desktop,
    Widget? action,
  }) => Row(
    children: [
      Expanded(
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: toggle,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 6,
              vertical: desktop ? 7 : 11,
            ),
            child: Row(
              children: [
                Icon(
                  expanded ? Icons.expand_more : Icons.chevron_right,
                  size: 15,
                  color: toggle == null
                      ? colors.onSurfaceVariant.withValues(alpha: 0.5)
                      : colors.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: type.labelMedium?.copyWith(
                      color: colors.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      ?action,
    ],
  );

  Widget navRow({
    required String title,
    required IconData icon,
    required bool active,
    bool primarySelection = false,
    required VoidCallback? onTap,
    required bool desktop,
    Key? rowKey,
    String? detail,
    String? subtitle,
    int count = 0,
    bool countStale = false,
    String? countLabel,
  }) => Semantics(
    key: rowKey,
    selected: active,
    label: countLabel,
    child: Tooltip(
      message: [title, ?subtitle, ?detail].join('\n'),
      excludeFromSemantics: true,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Material(
          color: active
              ? (primarySelection && (desktop || widget.integratedMacChrome)
                    ? colors.primaryContainer
                    : colors.surfaceContainerHigh)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(6),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: desktop ? 32 : 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 5),
                child: Row(
                  children: [
                    // A narrow brand marker and weight, not a bright card,
                    // indicate the actual selected project/session.
                    Container(
                      width: 2,
                      height: 17,
                      decoration: BoxDecoration(
                        color:
                            active &&
                                (primarySelection ||
                                    (!desktop && !widget.integratedMacChrome))
                            ? colors.primary
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      icon,
                      size: 16,
                      color:
                          active &&
                              (primarySelection ||
                                  (!desktop && !widget.integratedMacChrome))
                          ? colors.primary
                          : colors.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: type.bodyMedium?.copyWith(
                              fontWeight: active
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                          if (subtitle != null)
                            Text(
                              subtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: type.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (count > 0) ...[
                      const SizedBox(width: 4),
                      countBadge(count, stale: countStale),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget countBadge(int count, {bool stale = false}) => Container(
    constraints: const BoxConstraints(minWidth: 19, minHeight: 19),
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: stale ? colors.surfaceContainerHigh : colors.tertiaryContainer,
      borderRadius: BorderRadius.circular(9),
    ),
    child: Text(
      '$count',
      textAlign: TextAlign.center,
      style: type.labelSmall?.copyWith(
        color: stale ? colors.onSurfaceVariant : colors.onTertiaryContainer,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  bool canCreateKind(String kind) =>
      widget.admin &&
      canMutate &&
      unsent == null &&
      pendingApproval == null &&
      (kind == 'project' || chosenProject != null || pendingCreate != null) &&
      (pendingCreate == null || pendingCreate!.binding.kind == kind);

  Widget? createGroupAction(String kind, {required bool desktop}) {
    if (!widget.admin || pendingCreate?.binding.kind == kind) return null;
    final project = kind == 'project';
    return compactIcon(
      key: ValueKey(project ? 'create-demo-project' : 'create-demo-session'),
      icon: Icons.add,
      tooltip: project
          ? tr('新建项目', 'New project')
          : tr('新建会话', 'New conversation'),
      action: canCreateKind(kind) ? () => create(kind) : null,
      desktop: desktop,
      color: colors.onSurfaceVariant,
      iconSize: 18,
    );
  }

  Widget retryCreateAction(String kind, {required bool desktop}) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      style: compactTextStyle(desktop: desktop),
      icon: const Icon(Icons.refresh, size: 16),
      onPressed: canCreateKind(kind) ? () => create(kind) : null,
      label: Text(
        kind == 'project'
            ? tr('重试创建项目', 'Retry project')
            : tr('重试创建会话', 'Retry conversation'),
      ),
    ),
  );

  Widget _projectNavRow(Json p, {required bool desktop}) {
    final id = p['id'] as String;
    final count = widget.integratedMacChrome
        ? _projectPendingSnapshot(id)
        : null;
    final detail = count != null && count > 0
        ? (widget.fresh
              ? tr('待审批 $count', 'Pending approvals: $count')
              : tr(
                  '上次已知待审批 $count · 当前待核实',
                  'Last known pending: $count · Unconfirmed',
                ))
        : null;
    return navRow(
      rowKey: ValueKey('workspace-project-$id'),
      title: projectTitle(p),
      icon: chosenProject == id ? Icons.folder_open : Icons.folder_outlined,
      active: chosenProject == id,
      desktop: desktop,
      detail: detail,
      count: count ?? 0,
      countStale: !widget.fresh,
      countLabel: detail,
      onTap: can && !locked ? () => chooseProject(id) : null,
    );
  }

  Widget _desktopNavigationList({
    required PageStorageKey<String> storageKey,
    required ScrollController controller,
    required List<Widget> rows,
    required bool shrinkWrap,
    required String label,
  }) => Semantics(
    container: true,
    explicitChildNodes: true,
    label: label,
    child: ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: Scrollbar(
        controller: controller,
        thumbVisibility: true,
        thickness: 3,
        radius: const Radius.circular(3),
        child: ListView(
          key: storageKey,
          controller: controller,
          primary: false,
          // Leave room for the thumb without covering row text or badges.
          padding: EdgeInsets.only(right: 5, bottom: shrinkWrap ? 0 : 10),
          shrinkWrap: shrinkWrap,
          children: rows,
        ),
      ),
    ),
  );

  Widget nav({required bool desktop}) {
    final searching = query.isNotEmpty;
    final byProjectId = {for (final p in projects) p['id']: p};
    // Search only the already-authorized snapshot. Results are directly
    // selectable across projects, with the owning project shown in each row.
    final filteredSessions = searching
        ? _matchingSearchSessions()
        : projectSessions;
    final matchingProjectIds = filteredSessions
        .map((s) => s['projectId'])
        .toSet();
    final filteredProjects = searching
        ? projects
              .where(
                (p) =>
                    matches(projectTitle(p)) ||
                    matchingProjectIds.contains(p['id']),
              )
              .toList()
        : projects;
    final projectHeading = sectionTitle(
      tr('项目', 'Projects'),
      projectsExpanded || searching,
      searching
          ? null
          : () => setState(() => projectsExpanded = !projectsExpanded),
      desktop: desktop,
      action: createGroupAction('project', desktop: desktop),
    );
    final sessionHeading = sectionTitle(
      searching ? tr('匹配会话', 'Matching chats') : tr('会话', 'Conversations'),
      conversationsExpanded || searching,
      searching
          ? null
          : () =>
                setState(() => conversationsExpanded = !conversationsExpanded),
      desktop: desktop,
      // A global result list has no single creation parent. Keep
      // an already-bound retry visible, but create in normal nav.
      action: searching ? null : createGroupAction('session', desktop: desktop),
    );
    final projectRetry = pendingCreate?.binding.kind == 'project'
        ? retryCreateAction('project', desktop: desktop)
        : null;
    final sessionRetry = pendingCreate?.binding.kind == 'session'
        ? retryCreateAction('session', desktop: desktop)
        : null;
    final projectRows = <Widget>[
      if (projectsExpanded || searching)
        for (final p in filteredProjects) _projectNavRow(p, desktop: desktop),
      if (query.isNotEmpty && filteredProjects.isEmpty)
        Padding(
          padding: const EdgeInsets.all(9),
          child: Text(
            tr('没有匹配的项目或会话', 'No matching projects or chats'),
            style: type.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          ),
        ),
      if (query.isEmpty && projects.isEmpty)
        Padding(
          padding: const EdgeInsets.all(9),
          child: Text(
            tr('暂无项目', 'No projects'),
            style: type.bodySmall?.copyWith(color: colors.onSurfaceVariant),
          ),
        ),
    ];
    final sessionRows = <Widget>[
      if (conversationsExpanded || searching) ...[
        if (!searching && projectSessions.isEmpty)
          Padding(
            padding: const EdgeInsets.all(9),
            child: Text(
              tr('这个项目暂无会话。', 'No conversations in this project.'),
              style: type.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
        if (searching &&
            filteredSessions.isEmpty &&
            filteredProjects.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(9),
            child: Text(
              tr('没有匹配的会话', 'No matching conversations'),
              style: type.bodySmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
        for (final s in filteredSessions)
          navRow(
            rowKey: ValueKey('workspace-session-${s['id']}'),
            title: sessionTitle(s),
            subtitle: searching
                ? tr(
                    '项目 · ${projectTitle(byProjectId[s['projectId']]!)}',
                    'In ${projectTitle(byProjectId[s['projectId']]!)}',
                  )
                : null,
            icon: Icons.chat_bubble_outline,
            active: selected == s['id'],
            primarySelection: true,
            detail: '${s['messageCount']} ${tr('条消息', 'messages')}',
            count: _sessionPendingCount(s),
            desktop: desktop,
            onTap: can && !locked ? () => chooseSession(s) : null,
          ),
      ],
    ];
    final lockedNotice = <Widget>[
      if (locked)
        Padding(
          padding: const EdgeInsets.all(9),
          child: Text(
            priorUncertainty
                ? tr(
                    '请求结果未知。同步后以原请求重试，不切换会话。',
                    'Request result unknown. Refresh and retry before switching.',
                  )
                : tr('正在提交请求，请等待主机响应。', 'Submitting; wait for the host.'),
            style: type.bodySmall?.copyWith(color: colors.error),
          ),
        ),
    ];
    return ColoredBox(
      color: desktop || widget.integratedMacChrome
          ? chromeSurface
          : colors.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: desktop || widget.integratedMacChrome
                ? const EdgeInsets.fromLTRB(14, 12, 14, 10)
                : const EdgeInsets.fromLTRB(13, 11, 13, 8),
            child: Text(
              tr('项目与会话', 'Projects & chats'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style:
                  (desktop || widget.integratedMacChrome
                          ? type.titleSmall
                          : type.titleMedium)
                      ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Semantics(
              label: tr('搜索项目或会话', 'Search projects or conversations'),
              child: Tooltip(
                message: tr('搜索项目或会话', 'Search projects or conversations'),
                excludeFromSemantics: true,
                child: TextField(
                  key: const ValueKey('workspace-search'),
                  controller: searchController,
                  focusNode: searchFocus,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: tr('搜索', 'Search'),
                    prefixIcon: const Icon(Icons.search, size: 16),
                    prefixIconConstraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 30,
                    ),
                    suffixIcon: searchController.text.isNotEmpty
                        ? compactIcon(
                            key: const ValueKey('clear-workspace-search'),
                            tooltip: desktop
                                ? tr('清除搜索（Esc）', 'Clear search (Esc)')
                                : tr('清除搜索', 'Clear search'),
                            icon: Icons.close,
                            iconSize: 15,
                            desktop: desktop,
                            color: colors.onSurfaceVariant,
                            action: () => clearSearch(keepFocus: desktop),
                          )
                        : desktop &&
                              defaultTargetPlatform == TargetPlatform.macOS
                        ? SizedBox(
                            width: 32,
                            child: Center(
                              child: Text(
                                '⌘F',
                                key: const ValueKey(
                                  'workspace-search-shortcut',
                                ),
                                style: type.labelSmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          )
                        : null,
                    suffixIconConstraints: const BoxConstraints(minWidth: 30),
                    isDense: true,
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: desktop ? 7 : 10,
                    ),
                    filled: true,
                    fillColor: desktop
                        ? colors.surfaceContainerHigh
                        : colors.surfaceContainer,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(7),
                      borderSide: BorderSide.none,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(7),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (_uniqueSearchSession != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(13, 5, 13, 0),
              child: Semantics(
                container: true,
                label: tr(
                  '按回车打开唯一匹配会话',
                  'Press Return to open the only matching conversation',
                ),
                child: ExcludeSemantics(
                  child: Tooltip(
                    message: tr(
                      '回车打开唯一匹配会话',
                      'Return: open the only matching conversation',
                    ),
                    excludeFromSemantics: true,
                    child: Row(
                      key: const ValueKey('workspace-search-return-hint'),
                      children: [
                        Icon(
                          Icons.keyboard_return,
                          size: 13,
                          color: colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            tr('打开匹配会话', 'Open matching chat'),
                            style: type.labelSmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 7),
          Expanded(
            child: LayoutBuilder(
              builder: (context, limits) {
                // Keep the project and conversation actions in view at normal
                // desktop heights even with many projects. Very short or
                // enlarged-text surfaces use the original continuous list.
                final split =
                    desktop &&
                    limits.maxHeight >= (pendingCreate == null ? 280 : 330) &&
                    MediaQuery.textScalerOf(context).scale(14) <= 20;
                if (!split) {
                  return ListView(
                    key: const PageStorageKey('axis-nav-combined-scroll'),
                    padding: const EdgeInsets.fromLTRB(7, 0, 7, 10),
                    children: [
                      projectHeading,
                      ?projectRetry,
                      ...projectRows,
                      SizedBox(height: desktop ? 15 : 10),
                      if (!desktop) const Divider(height: 1),
                      sessionHeading,
                      ?sessionRetry,
                      ...sessionRows,
                      ...lockedNotice,
                    ],
                  );
                }
                return Padding(
                  padding: const EdgeInsets.fromLTRB(7, 0, 7, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      projectHeading,
                      ?projectRetry,
                      if (projectRows.isNotEmpty)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: limits.maxHeight * 0.40,
                          ),
                          child: _desktopNavigationList(
                            storageKey: const PageStorageKey(
                              'axis-project-list-scroll',
                            ),
                            controller: _projectNavScroll,
                            rows: projectRows,
                            shrinkWrap: true,
                            label: tr('项目列表', 'Project list'),
                          ),
                        ),
                      const SizedBox(height: 7),
                      const Divider(height: 1),
                      const SizedBox(height: 7),
                      sessionHeading,
                      ?sessionRetry,
                      Expanded(
                        child: _desktopNavigationList(
                          storageKey: const PageStorageKey(
                            'axis-session-list-scroll',
                          ),
                          controller: _sessionNavScroll,
                          rows: [...lockedNotice, ...sessionRows],
                          shrinkWrap: false,
                          label: tr('会话列表', 'Conversation list'),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  String bodyText(Json m) {
    final body = m['body'].toString();
    final role = m['role'];
    // Candidate workbench has already validated all output provenance. Never
    // apply demo-script display rewrites to genuine model-generated text.
    if (widget.candidateMode) return body;
    if (role == 'assistant') {
      // Only these complete fixed scripts have a shorter display version.
      // No prefix matching, no editing the journal, no hiding arbitrary text.
      // A separate original-host-copy action remains available to the user.
      final concise = switch (body) {
        '你好！这是本地演练助手。你输入文字后，主机将保存消息并返回固定的演练回执。没有接入任何真实模型，也不会运行命令。' => tr(
          '你好！发送消息即可体验双端同步。',
          'Hello. Send a message to try device synchronization.',
        ),
        '新的演练会话已建立。你可以输入文字体验双端同步；这里不会调用模型或运行命令。' => tr(
          '新会话已建立。',
          'New conversation created.',
        ),
        '本地演练回执：已将你的消息保存到主机。此回复由固定程序生成，没有调用 AI。你可以通过「创建演练审批」体验下一步，或切换到另一个设备观察同一会话。' =>
          tr('消息已保存到主机。', 'Message stored on the host.'),
        _ => null,
      };
      if (concise != null) return concise;
    }
    if (role != 'system') return body;
    // Exact known safety records retain the complete substantive boundary.
    return switch (body) {
      '主机提出一项演练审批：保存无害数据库标记。需要你明确批准或拒绝；不会操作任何真实文件。' => tr(
        '主机提出一项审批：保存无害数据库标记。需要你明确批准或拒绝；不会操作任何真实文件。',
        'Host requested approval for a harmless database marker. Explicit approval or rejection is required. No real files will be changed.',
      ),
      '演练审批已批准：主机保存了一条无害数据库标记（1 次）。' => tr(
        '审批已批准：主机保存了一条无害数据库标记（1 次）。',
        'Approved: exactly one harmless database marker was stored.',
      ),
      '演练审批已拒绝：未保存标记（0 次）。' => tr(
        '审批已拒绝：未保存标记（0 次）。',
        'Rejected: no marker was stored.',
      ),
      _ => body,
    };
  }

  Future<void> copyMessage(String text, {bool code = false}) async {
    var copied = true;
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on PlatformException {
      copied = false;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            copied
                ? (code
                      ? tr('代码原文已复制', 'Code source copied')
                      : tr('消息已复制', 'Message copied'))
                : tr('复制失败，请重试', 'Copy failed. Try again.'),
          ),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  String messageTime(Json message) {
    final timestamp = message['createdAt'];
    if (timestamp is! int) return '';
    final local = DateTime.fromMillisecondsSinceEpoch(timestamp);
    return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  Widget bubble(Json m, {required bool desktop}) {
    final role = m['role'], user = role == 'user', system = role == 'system';
    final text = bodyText(m);
    final raw = m['body'].toString();
    // System and approval/journal events are always literal, not interpreted.
    final document = (role == 'assistant' || user)
        ? MessageDocument.parse(text)
        : MessageDocument.plain(text);
    final time = messageTime(m);
    final label = user
        ? tr('我 / 授权设备', 'You / paired device')
        : system
        ? tr('主机事件', 'Host event')
        : (widget.candidateMode &&
              role == 'assistant' &&
              (widget.data['localCandidate']?['provenance'] as List? ?? []).any(
                (p) => p is Json && p['messageId'] == m['id'],
              ))
        ? tr('Qwen · 本机生成', 'Qwen · Locally generated')
        : tr('系统回执', 'System receipt');
    final muted = type.labelSmall?.copyWith(color: colors.onSurfaceVariant);
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: user ? 564 : 704),
        child: Column(
          crossAxisAlignment: user
              ? CrossAxisAlignment.end
              : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!user) ...[
                  Icon(
                    system ? Icons.info_outline : Icons.receipt_long_outlined,
                    size: 15,
                    color: system ? colors.onSurfaceVariant : colors.primary,
                  ),
                  const SizedBox(width: 7),
                ],
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: muted?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                if (time.isNotEmpty) ...[
                  const SizedBox(width: 7),
                  Text(time, style: muted),
                ],
                const SizedBox(width: 4),
                TextFieldTapRegion(
                  child: compactIcon(
                    key: ValueKey('axis-copy-message-${m['id']}'),
                    tooltip: document.formatted
                        ? tr(
                            '复制完整消息原文（含 Markdown）',
                            'Copy full message source (Markdown)',
                          )
                        : tr('复制消息', 'Copy message'),
                    action: () => unawaited(copyMessage(text)),
                    icon: Icons.content_copy,
                    color: colors.onSurfaceVariant,
                    desktop: desktop,
                    iconSize: 15,
                  ),
                ),
                if (raw != text)
                  TextFieldTapRegion(
                    child: compactIcon(
                      key: ValueKey('axis-copy-host-source-${m['id']}'),
                      tooltip: tr('复制主机原文', 'Copy original host message'),
                      action: () => unawaited(copyMessage(raw)),
                      icon: Icons.description_outlined,
                      color: colors.onSurfaceVariant,
                      desktop: desktop,
                      iconSize: 15,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 3),
            Container(
              decoration: user
                  ? BoxDecoration(
                      color: colors.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(10),
                    )
                  : system
                  ? BoxDecoration(
                      color: colors.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(6),
                      border: Border(
                        left: BorderSide(
                          color: colors.outlineVariant,
                          width: 2,
                        ),
                      ),
                    )
                  : null,
              padding: user || system
                  ? const EdgeInsets.symmetric(horizontal: 12, vertical: 8)
                  : const EdgeInsets.only(left: 22, right: 3),
              // Passive Text/Text.rich only. No SelectableText native AX
              // crash path, no HTML, link gestures, remote assets or plugins.
              child: MessageContent(
                document: document,
                english: widget.english,
                desktop: desktop,
                messageId: m['id'].toString(),
                onCopyCode: (code) => unawaited(copyMessage(code, code: true)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget centeredContent(Widget child, {double maxWidth = 744}) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );

  String _historyLabel() {
    switch (_historyError) {
      case 'unavailable':
        return tr(
          '旧版主机无法读取历史，请更新后重连。',
          'History unavailable on this host. Update and reconnect.',
        );
      case 'changed':
        return tr(
          '会话已更新，可重新读取历史。',
          'Conversation changed. Reload history if needed.',
        );
      case 'failed':
        return tr('历史读取失败，可手动重试。', 'History request failed. Retry manually.');
    }
    if (!historyEnabled) {
      return tr(
        '显示最新 100 条消息，历史保存在主机。',
        'Showing the latest 100 messages; host retains history.',
      );
    }
    if (messages.length >= _historyCap && messageCount > messages.length) {
      return tr(
        '已达 500 条显示上限，其余记录保存在主机。',
        '500-message display limit reached; older records remain on the host.',
      );
    }
    if (_historyExhausted && messageCount > messages.length) {
      return tr(
        '已到主机返回的最早历史，请刷新核对。',
        'Reached earliest returned history. Refresh to verify.',
      );
    }
    return tr(
      '${messages.length} / $messageCount 条消息 · 向上滚动',
      '${messages.length} / $messageCount messages · Scroll up',
    );
  }

  Widget _historyHeader({required bool desktop}) => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: chatGutter(desktop, false),
      vertical: 4,
    ),
    child: centeredContent(
      LayoutBuilder(
        builder: (context, limits) {
          final label = Text(
            _historyLabel(),
            style: type.labelSmall?.copyWith(
              color: _historyError == null
                  ? colors.onSurfaceVariant
                  : colors.error,
            ),
          );
          if (!olderAvailable) {
            return Align(alignment: Alignment.centerLeft, child: label);
          }
          final action = TextButton(
            key: const ValueKey('load-older-history'),
            style: compactTextStyle(desktop: desktop),
            onPressed: !_historyLoading && widget.fresh && !widget.busy
                ? () => unawaited(_loadOlder())
                : null,
            child: Text(
              _historyLoading
                  ? tr('读取中…', 'Loading…')
                  : tr('加载更早消息', 'Load older'),
            ),
          );
          // Keep the complete status readable even when the inspector and
          // project list reduce the available conversation width.
          if (limits.maxWidth < 340 ||
              MediaQuery.textScalerOf(context).scale(14) > 19) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                label,
                Align(alignment: Alignment.centerRight, child: action),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: label),
              const SizedBox(width: 8),
              action,
            ],
          );
        },
      ),
    ),
  );

  Widget _messageRow(Json message, bool desktop) => Padding(
    key: ValueKey('axis-message-${message['id']}'),
    padding: EdgeInsets.only(bottom: desktop ? 16 : 12),
    child: centeredContent(
      SizedBox(
        width: double.infinity,
        child: bubble(message, desktop: desktop),
      ),
    ),
  );

  Widget _messageList(bool desktop, bool compact) {
    final rows = messages;
    final padding = EdgeInsets.fromLTRB(
      chatGutter(desktop, compact),
      compact ? 8 : (desktop ? 16 : 17),
      chatGutter(desktop, compact),
      10,
    );
    final key = PageStorageKey('axis-chat-scroll-${selected ?? ''}');
    if (!historyEnabled) {
      return ListView.builder(
        key: key,
        controller: messageScroll,
        padding: padding,
        itemCount: rows.length,
        itemBuilder: (_, i) => _messageRow(rows[i], desktop),
      );
    }
    // Flutter's directed slivers grow upward before the center key. Loaded
    // history inserts above the immutable previous window without adjusting
    // the old viewport by an estimated message height. Both halves stay lazy.
    const center = ValueKey('axis-chat-history-center');
    final anchor = _historyAnchor;
    final split = anchor == null
        ? 0
        : rows.indexWhere((m) => m['seq'] == anchor);
    final boundary = split < 0 ? 0 : split;
    return CustomScrollView(
      key: key,
      controller: messageScroll,
      center: center,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: padding.left),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (_, i) => _messageRow(rows[boundary - 1 - i], desktop),
              childCount: boundary,
            ),
          ),
        ),
        SliverPadding(
          key: center,
          padding: padding,
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              (_, i) => _messageRow(rows[boundary + i], desktop),
              childCount: rows.length - boundary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _latestOverlay({required bool desktop}) {
    final label = tr('回到最新消息', 'Jump to latest message');
    return ValueListenableBuilder<
      ({String? session, Object? scope, bool away})?
    >(
      valueListenable: _latestPosition,
      builder: (_, state, _) {
        if (state == null ||
            !state.away ||
            state.session != selected ||
            state.scope != widget.historyScope) {
          return const SizedBox.shrink();
        }
        return LayoutBuilder(
          builder: (_, constraints) {
            // On tiny keyboard-obscured screens, the overlay cannot cover
            // the remaining reading viewport or composer.
            if (constraints.maxHeight < 64 || constraints.maxWidth < 144) {
              return const SizedBox.shrink();
            }
            return Align(
              alignment: desktop
                  ? Alignment.bottomCenter
                  : Alignment.bottomRight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 7),
                child: TextFieldTapRegion(
                  child: Material(
                    color: colors.surfaceContainerHigh,
                    elevation: 1,
                    shape: StadiumBorder(
                      side: BorderSide(color: colors.outlineVariant),
                    ),
                    child: Tooltip(
                      message: label,
                      excludeFromSemantics: true,
                      child: TextButton(
                        key: const ValueKey('axis-jump-to-latest'),
                        style: TextButton.styleFrom(
                          minimumSize: Size(0, desktop ? 34 : 44),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 4,
                          ),
                          tapTargetSize: desktop
                              ? MaterialTapTargetSize.shrinkWrap
                              : MaterialTapTargetSize.padded,
                        ),
                        onPressed: _jumpToLatest,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.keyboard_arrow_down, size: 18),
                            const SizedBox(width: 3),
                            Flexible(
                              child: Text(
                                desktop
                                    ? tr('回到最新', 'Jump to latest')
                                    : tr('最新', 'Latest'),
                                semanticsLabel: label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _chatWithLatest(bool desktop, bool compact) => Stack(
    fit: StackFit.expand,
    children: [
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) _scheduleLatestPosition();
          return false;
        },
        child: NotificationListener<ScrollNotification>(
          onNotification: _observeChatScroll,
          child: _messageList(desktop, compact),
        ),
      ),
      Positioned.fill(child: _latestOverlay(desktop: desktop)),
    ],
  );

  Widget conversation({required bool desktop, required bool composerRoute}) {
    if (!showConversation) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.chat_bubble_outline,
                size: 34,
                color: colors.onSurfaceVariant,
              ),
              const SizedBox(height: 15),
              Text(
                tr('从会话开始', 'Start with a conversation'),
                style: type.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(
                tr(
                  '选择项目与会话，或创建新的会话。',
                  'Choose a project and conversation, or create a chat.',
                ),
                textAlign: TextAlign.center,
                style: type.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 18),
              if (widget.admin)
                FilledButton(
                  onPressed: canMutate && chosenProject != null && !locked
                      ? () => create('session')
                      : null,
                  child: Text(tr('新建会话', 'New conversation')),
                ),
            ],
          ),
        ),
      );
    }
    final s = selectedSession!;
    return LayoutBuilder(
      builder: (ctx, limits) {
        final compact =
            limits.maxHeight < 360 || MediaQuery.viewInsetsOf(ctx).bottom > 0;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!compact && !desktop && !widget.integratedMacChrome)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 9, 16, 9),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Tooltip(
                      message: selectedProjectTitle,
                      excludeFromSemantics: true,
                      child: Text(
                        selectedProjectTitle,
                        style: type.labelSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Tooltip(
                      message: sessionTitle(s),
                      excludeFromSemantics: true,
                      child: Text(
                        sessionTitle(s),
                        style: type.titleMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            if (!compact && (desktop || widget.integratedMacChrome))
              Padding(
                padding: EdgeInsets.fromLTRB(
                  chatGutter(desktop, false),
                  desktop && widget.integratedMacChrome ? 9 : 11,
                  chatGutter(desktop, false),
                  desktop && widget.integratedMacChrome ? 9 : 12,
                ),
                child: centeredContent(
                  SizedBox(
                    key: const ValueKey('axis-conversation-heading'),
                    width: double.infinity,
                    child: desktop && widget.integratedMacChrome
                        ? _desktopConversationHeading(s)
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Tooltip(
                                message: sessionTitle(s),
                                excludeFromSemantics: true,
                                child: Text(
                                  sessionTitle(s),
                                  style:
                                      (desktop
                                              ? type.titleLarge
                                              : type.titleMedium)
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                          ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Tooltip(
                                message: selectedProjectTitle,
                                excludeFromSemantics: true,
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.folder_outlined,
                                      size: 13,
                                      color: colors.onSurfaceVariant,
                                    ),
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: Text(
                                        selectedProjectTitle,
                                        style: type.labelSmall?.copyWith(
                                          color: colors.onSurfaceVariant,
                                        ),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            if (!compact && !desktop && !widget.integratedMacChrome)
              const Divider(height: 1),
            if (!compact && (desktop || widget.integratedMacChrome))
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: chatGutter(desktop, false),
                ),
                child: centeredContent(const Divider(height: 1)),
              ),
            if (widget.notice.isNotEmpty)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  chatGutter(desktop, compact),
                  8,
                  chatGutter(desktop, compact),
                  4,
                ),
                child: centeredContent(
                  Text(
                    widget.notice,
                    maxLines: compact ? 1 : 3,
                    overflow: TextOverflow.ellipsis,
                    style: type.bodySmall?.copyWith(
                      color: widget.noticeIsInformational
                          ? colors.onSurfaceVariant
                          : colors.error,
                    ),
                  ),
                ),
              ),
            if (widget.busy) const LinearProgressIndicator(minHeight: 2),
            if (!compact &&
                (messageCount > messages.length ||
                    _historyCache != null ||
                    _historyError != null))
              _historyHeader(desktop: desktop),
            Expanded(
              child: messages.isEmpty
                  ? Center(
                      child: Text(
                        tr('发送第一条消息', 'Send the first message'),
                        style: type.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    )
                  : _chatWithLatest(desktop, compact),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: limits.maxHeight * (compact ? 0.82 : 0.62),
              ),
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  desktop || widget.integratedMacChrome
                      ? chatGutter(desktop, compact)
                      : 12,
                  desktop || widget.integratedMacChrome ? 6 : 3,
                  desktop || widget.integratedMacChrome
                      ? chatGutter(desktop, compact)
                      : 12,
                  compact
                      ? 4
                      : desktop || widget.integratedMacChrome
                      ? 14
                      : 10,
                ),
                child: centeredContent(
                  ListenableBuilder(
                    listenable: composerFocus,
                    builder: (context, child) => Container(
                      key: const ValueKey('axis-composer-frame'),
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(
                          desktop || widget.integratedMacChrome ? 14 : 11,
                        ),
                        border: Border.all(
                          color:
                              desktop &&
                                  composerFocus.hasFocus &&
                                  unsent == null
                              ? colors.primary
                              : colors.outlineVariant,
                        ),
                      ),
                      child: child,
                    ),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        12,
                        compact ||
                                (desktop &&
                                    widget.integratedMacChrome &&
                                    !widget.candidateMode)
                            ? 5
                            : 8,
                        12,
                        compact ||
                                (desktop &&
                                    widget.integratedMacChrome &&
                                    !widget.candidateMode)
                            ? 5
                            : 8,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (unsent != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Text(
                                widget.candidateMode
                                    ? (widget.candidateState == 'pending'
                                          ? tr(
                                              '本机模型正在生成回复。',
                                              'Local model is generating a reply.',
                                            )
                                          : tr(
                                              '原请求待核实，只读取记录，不会重发。',
                                              'Original request unconfirmed; read only, never resend.',
                                            ))
                                    : unsent!.wasUncertain
                                    ? tr(
                                        '上次请求结果未知，可同步后重试原请求。',
                                        'Previous result unknown. Refresh and retry the same request.',
                                      )
                                    : tr(
                                        '正在提交消息，请等待主机响应。',
                                        'Submitting message; wait for the host.',
                                      ),
                                maxLines: compact ? 2 : 3,
                                overflow: TextOverflow.ellipsis,
                                style: type.bodySmall?.copyWith(
                                  color: colors.error,
                                ),
                              ),
                            ),
                          TextField(
                            key: const ValueKey('composer'),
                            controller: composer,
                            focusNode: composerFocus,
                            readOnly: widget.candidateMode
                                ? false
                                : _composerReadOnly,
                            canRequestFocus: widget.candidateMode
                                ? true
                                : !_composerSendActive,
                            inputFormatters: widget.candidateMode
                                ? [
                                    TextInputFormatter.withFunction(
                                      (oldValue, newValue) =>
                                          unsent != null ||
                                              widget.candidateState ==
                                                  'pending' ||
                                              widget.candidateState == 'unknown'
                                          ? oldValue
                                          : newValue,
                                    ),
                                    FilteringTextInputFormatter.deny(
                                      RegExp(
                                        r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069\ufeff]',
                                      ),
                                    ),
                                  ]
                                : null,
                            minLines: 1,
                            maxLines: compact
                                ? 1
                                : (desktop && limits.maxHeight >= 560 ? 6 : 4),
                            maxLength: 2000,
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: tr('输入消息…', 'Write a message…'),
                              filled: false,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              contentPadding: EdgeInsets.symmetric(
                                horizontal: 3,
                                vertical:
                                    desktop &&
                                        widget.integratedMacChrome &&
                                        !widget.candidateMode
                                    ? 6
                                    : 9,
                              ),
                              counterText: '',
                            ),
                          ),
                          if (!compact) const SizedBox(height: 3),
                          composerActions(
                            compact: compact,
                            desktop: desktop,
                            composerRoute: composerRoute,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  bool get _supportsShiftSend =>
      widget.integratedMacChrome ||
      {
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      }.contains(defaultTargetPlatform);

  Widget composerActions({
    required bool compact,
    required bool desktop,
    required bool composerRoute,
  }) {
    // The normal native desktop conversation uses a quieter utility row.
    // Candidate and compact/mobile routes retain their original disclosures.
    final quietDesktop =
        desktop &&
        widget.integratedMacChrome &&
        !widget.candidateMode &&
        !compact;
    final hintText = widget.candidateMode
        ? tr(
            'Cmd/Shift+Enter 发送 · Enter 换行 · 最多 512 字符',
            'Cmd/Shift+Enter send · Enter newline · Max 512 characters',
          )
        : desktop || widget.integratedMacChrome
        ? (_supportsShiftSend
              ? tr(
                  'Cmd/Shift+Enter 发送 · Enter 换行 · 勿输入密钥',
                  'Cmd/Shift+Enter send · Enter newline · No secrets',
                )
              : tr('Cmd+Enter 发送 · 勿输入密钥', 'Cmd+Enter Send · No secrets'))
        : tr('勿输入密钥', 'Do not enter secrets');
    final hint = Tooltip(
      message: hintText,
      child: Text(
        quietDesktop ? tr('勿输入密钥', 'No secrets') : hintText,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: type.labelSmall?.copyWith(color: colors.onSurfaceVariant),
      ),
    );
    final routeHint = composerRoute
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ConversationRouteBadge(
                route: widget.candidateMode
                    ? ConversationRoutePresentation.localCandidate(
                        fresh: widget.fresh,
                      )
                    : ConversationRoutePresentation.localDemo(
                        fresh: widget.fresh,
                      ),
                english: widget.english,
              ),
              const SizedBox(height: 3),
              hint,
            ],
          )
        : hint;
    Widget approvalControl(bool short) {
      final fullLabel = pendingApproval != null
          ? tr('重试原审批请求', 'Retry approval request')
          : tr('创建审批', 'Create approval');
      final canCreateApproval =
          canMutate &&
          sessionBindingMatches &&
          unsent == null &&
          pendingCreate == null;
      if (quietDesktop && pendingApproval == null) {
        return compactIcon(
          key: const ValueKey('axis-composer-create-approval'),
          icon: Icons.rule,
          tooltip: fullLabel,
          action: canCreateApproval ? createApproval : null,
          desktop: true,
          color: colors.onSurfaceVariant,
        );
      }
      final button = TextButton.icon(
        style: compactTextStyle(desktop: desktop).merge(
          TextButton.styleFrom(
            foregroundColor: pendingApproval != null
                ? colors.error
                : colors.onSurfaceVariant,
          ),
        ),
        onPressed: canCreateApproval ? createApproval : null,
        icon: const Icon(Icons.rule, size: 16),
        label: Text(
          short && pendingApproval == null ? tr('审批', 'Approval') : fullLabel,
        ),
      );
      // The narrow layout keeps a clear secondary action on the send row;
      // its full demo/retry meaning remains explicit and accessible.
      return short && pendingApproval == null
          ? Tooltip(message: fullLabel, child: button)
          : button;
    }

    Widget actionButtons(bool short) => Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 7,
      runSpacing: 4,
      children: [
        if (!widget.candidateMode &&
            widget.admin &&
            (!compact || pendingApproval != null))
          approvalControl(short),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: composer,
          builder: (context, value, _) => Tooltip(
            message: _supportsShiftSend
                ? tr(
                    '发送（Cmd+Enter 或 Shift+Enter）',
                    'Send (Cmd+Enter or Shift+Enter)',
                  )
                : tr('发送', 'Send'),
            child: FilledButton.icon(
              key: const ValueKey('send'),
              style: quietDesktop && unsent == null
                  ? FilledButton.styleFrom(
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    )
                  : null,
              onPressed:
                  canSendMessage &&
                      sessionBindingMatches &&
                      pendingApproval == null &&
                      pendingCreate == null &&
                      (widget.candidateMode
                          ? messageBodyValid(value.text.trim())
                          : (unsent != null || value.text.trim().isNotEmpty))
                  ? send
                  : null,
              icon: const Icon(Icons.arrow_upward, size: 17),
              label: Text(
                unsent != null
                    ? (widget.candidateMode
                          ? tr('待核实', 'Pending verification')
                          : tr('重试原消息', 'Retry message'))
                    : tr('发送', 'Send'),
              ),
            ),
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final buttons = actionButtons(constraints.maxWidth < 280);
        if (!compact &&
            constraints.maxWidth >=
                (quietDesktop && unsent == null && pendingApproval == null
                    ? 360
                    : 520) &&
            MediaQuery.textScalerOf(context).scale(14) <= 18) {
          return Row(
            children: [
              Expanded(child: routeHint),
              const SizedBox(width: 8),
              buttons,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            buttons,
            if (!compact || composerRoute)
              Padding(padding: const EdgeInsets.only(top: 3), child: routeHint),
          ],
        );
      },
    );
  }

  Widget _inspectorFilter({
    required String label,
    required bool pending,
    required bool desktop,
  }) {
    final active = pendingInspectorOnly == pending;
    return Semantics(
      selected: active,
      child: TextButton(
        key: ValueKey(pending ? 'inspector-pending' : 'inspector-all'),
        style: TextButton.styleFrom(
          backgroundColor: active
              ? colors.surfaceContainerHigh
              : Colors.transparent,
          foregroundColor: active ? colors.onSurface : colors.onSurfaceVariant,
          minimumSize: Size(0, desktop ? 32 : 44),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          tapTargetSize: desktop
              ? MaterialTapTargetSize.shrinkWrap
              : MaterialTapTargetSize.padded,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
        onPressed: () => setState(() => pendingInspectorOnly = pending),
        child: Text(
          label,
          style: TextStyle(
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget approvals({required bool desktop}) {
    final scoped = showConversation ? actions : const <Json>[];
    final visible = pendingInspectorOnly
        ? scoped.where(_needsAttention).toList()
        : scoped;
    final heading = !showConversation
        ? tr('请先选择会话', 'Choose a conversation')
        : scoped.isEmpty
        ? tr('暂无审批记录', 'No approval records')
        : tr('暂无待处理审批', 'Nothing pending');
    final detail = !showConversation
        ? tr('审批与结果跟随当前会话。', 'Approvals follow the selected conversation.')
        : scoped.isEmpty
        ? tr(
            '创建审批后，原请求和处理结果会显示在这里。',
            'Approval requests and their results appear here.',
          )
        : tr('在「全部」查看已有的审批结果。', 'Open All to see recorded results.');
    return ColoredBox(
      color: desktop || widget.integratedMacChrome
          ? chromeSurface
          : colors.surfaceContainerLow,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: desktop || widget.integratedMacChrome
                ? const EdgeInsets.fromLTRB(14, 12, 14, 10)
                : const EdgeInsets.fromLTRB(13, 11, 13, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    tr('审批与结果', 'Approvals & results'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        (desktop || widget.integratedMacChrome
                                ? type.titleSmall
                                : type.titleMedium)
                            ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                Text(
                  '${scoped.length} ${tr('条记录', 'records')}',
                  style: type.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: desktop || widget.integratedMacChrome
                ? const EdgeInsets.fromLTRB(14, 0, 14, 8)
                : const EdgeInsets.fromLTRB(12, 0, 12, 7),
            child: Text(
              tr('仅当前会话', 'This conversation only'),
              style: type.labelSmall?.copyWith(color: colors.onSurfaceVariant),
            ),
          ),
          Padding(
            padding: desktop || widget.integratedMacChrome
                ? const EdgeInsets.fromLTRB(12, 0, 12, 10)
                : const EdgeInsets.fromLTRB(10, 0, 10, 7),
            child: Wrap(
              spacing: 4,
              children: [
                _inspectorFilter(
                  label: tr('全部', 'All'),
                  pending: false,
                  desktop: desktop,
                ),
                _inspectorFilter(
                  label: '${tr('待处理', 'Pending')} ($pendingCount)',
                  pending: true,
                  desktop: desktop,
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              key: PageStorageKey(
                'axis-approvals-scroll-${selected ?? ''}-${pendingInspectorOnly ? 'pending' : 'all'}',
              ),
              padding: const EdgeInsets.fromLTRB(11, 10, 11, 12),
              children: [
                if (visible.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 22,
                      horizontal: 7,
                    ),
                    child: Column(
                      children: [
                        Icon(
                          Icons.verified_user_outlined,
                          size: 24,
                          color: colors.onSurfaceVariant,
                        ),
                        const SizedBox(height: 9),
                        Text(
                          heading,
                          style: type.titleSmall,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 5),
                        Text(
                          detail,
                          textAlign: TextAlign.center,
                          style: type.bodySmall?.copyWith(
                            color: colors.onSurfaceVariant,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                for (final action in visible) ...[
                  widget.approvalTile(action),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _desktopConversationHeading(Json session) => LayoutBuilder(
    builder: (context, limits) {
      final project = Tooltip(
        message: selectedProjectTitle,
        excludeFromSemantics: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.folder_outlined,
              size: 14,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                selectedProjectTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.labelMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
      final heading = Tooltip(
        message: sessionTitle(session),
        excludeFromSemantics: true,
        child: Text(
          sessionTitle(session),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: type.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
      );
      // Dense breadcrumb at ample widths, otherwise preserve the exact title
      // with its own line. No change to the central content/gutter alignment.
      if (limits.maxWidth >= 520 &&
          MediaQuery.textScalerOf(context).scale(14) <= 18) {
        return Row(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: limits.maxWidth * 0.30),
              child: project,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9),
              child: Icon(
                Icons.chevron_right,
                size: 15,
                color: colors.onSurfaceVariant,
              ),
            ),
            Expanded(child: heading),
          ],
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [project, const SizedBox(height: 4), heading],
      );
    },
  );

  Widget _connectionStatus({required bool quiet}) => Tooltip(
    message:
        '${widget.fresh ? tr('已同步', 'Synchronized') : tr('状态未知', 'State unknown')} · ${widget.deviceName} · ${widget.host} · ${tr('记录', 'Seq')} ${widget.sequence}',
    child: LayoutBuilder(
      builder: (context, limits) {
        final icon = Icon(
          widget.fresh ? Icons.check_circle_outline : Icons.cloud_off_outlined,
          color: widget.fresh
              ? (quiet ? colors.onSurfaceVariant : colors.primary)
              : colors.error,
          size: limits.maxWidth.clamp(0.0, 15.0).toDouble(),
        );
        // Keep the actual sync indicator and complete tooltip when an extremely
        // narrow shell has too little room for the label plus icon.
        if (limits.maxWidth < 42) {
          return Align(alignment: Alignment.centerLeft, child: icon);
        }
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            icon,
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                limits.maxWidth < 100
                    ? (widget.fresh ? tr('已同步', 'Synced') : tr('未知', 'Unknown'))
                    : (widget.fresh
                          ? tr('已同步', 'Synchronized')
                          : tr('状态未知', 'State unknown')),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.labelMedium?.copyWith(
                  color: widget.fresh
                      ? (quiet ? colors.onSurfaceVariant : colors.onSurface)
                      : colors.error,
                ),
              ),
            ),
          ],
        );
      },
    ),
  );

  Widget _demoMode({required bool shortChrome, bool narrowPhone = false}) =>
      widget.candidateMode
      ? ConversationRouteBadge(
          route: ConversationRoutePresentation.localCandidate(
            fresh: widget.fresh,
          ),
          english: widget.english,
        )
      : Tooltip(
          message: tr(
            '本机记录：固定回执，不接入真实模型、命令或工程文件。',
            'Local records: scripted replies; no live model, command or project file connection.',
          ),
          child: Text(
            shortChrome
                ? tr('本机记录', 'Local records')
                : narrowPhone
                ? tr('本机记录', 'Local records')
                : tr('本机记录', 'Local records'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: type.labelSmall?.copyWith(color: colors.onSurfaceVariant),
          ),
        );

  // Mac chrome follows the compact inspector controls of a desktop editor:
  // the icon toggles the panel, the count is data (not a permanent label).
  // Keep the full action, count and uncertain status in accessibility/tooltip.
  Widget _desktopApprovalControl(bool wide) {
    final expanded = wide ? rightOpen : tab == 2;
    final needsAttention = widget.fresh && pendingCount > 0;
    final foreground = needsAttention
        ? colors.onTertiaryContainer
        : colors.onSurfaceVariant;
    final label = !widget.fresh
        ? tr(
            '审批待核实，上次已知 $pendingCount 条',
            'Approval status unconfirmed, $pendingCount last known',
          )
        : tr('审批，待处理 $pendingCount 条', 'Approvals, $pendingCount pending');
    final tooltip = !widget.fresh
        ? tr(
            '审批状态待核实 · 上次已知 $pendingCount 条 · 点击查看面板',
            'Approval status unconfirmed · $pendingCount last known · Open panel',
          )
        : '${expanded ? tr('隐藏审批面板', 'Hide approvals') : tr('显示审批面板', 'Show approvals')} · $pendingCount ${tr('待处理', 'pending')} (⌥⌘2)';
    return Semantics(
      selected: expanded,
      button: true,
      label: label,
      child: Tooltip(
        message: tooltip,
        child: TextButton(
          key: const ValueKey('axis-workspace-approval-toggle'),
          onPressed: () => _toggleRight(wide),
          style: compactTextStyle(desktop: true).copyWith(
            minimumSize: const WidgetStatePropertyAll(Size(32, 32)),
            padding: const WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 7, vertical: 4),
            ),
            backgroundColor: WidgetStatePropertyAll(
              needsAttention
                  ? colors.tertiaryContainer
                  : expanded
                  ? colors.surfaceContainerHigh
                  : Colors.transparent,
            ),
            foregroundColor: WidgetStatePropertyAll(foreground),
          ),
          child: ExcludeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(widget.fresh ? Icons.rule : Icons.help_outline, size: 17),
                if (pendingCount > 0) ...[
                  const SizedBox(width: 4),
                  Text(
                    pendingCount > 99 ? '99+' : '$pendingCount',
                    key: const ValueKey('axis-approval-count'),
                    style: type.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: foreground,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget top(
    double width, {
    required bool composerRoute,
    required bool bottomSettings,
  }) {
    final desktop = width >= 720;
    final wide = width >= 1050;
    final integrated = widget.integratedMacChrome;
    final compactChrome = desktop || integrated;
    final shortChrome = integrated && width < 640;
    final constrainedPhone =
        !desktop &&
        (width < 360 || MediaQuery.textScalerOf(context).scale(14) > 19);
    final menuIconStyle = integrated
        ? IconButton.styleFrom(
            fixedSize: const Size.square(32),
            minimumSize: const Size.square(32),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          )
        : null;
    final busy = localBusy || locked;
    return Material(
      key: const ValueKey('axis-workspace-toolbar'),
      color: compactChrome ? chromeSurface : colors.surfaceContainerLow,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 8, vertical: desktop ? 4 : 3),
        child: Row(
          children: [
            if (integrated)
              const SizedBox(
                key: ValueKey('axis-native-traffic-light-spacer'),
                width: 78,
                height: 32,
              ),
            if (desktop)
              compactIcon(
                tooltip:
                    '${leftOpen ? tr('隐藏项目与会话', 'Hide projects') : tr('显示项目与会话', 'Show projects')}${integrated ? ' (⌥⌘1)' : ''}',
                action: _toggleLeft,
                icon: leftOpen
                    ? Icons.view_sidebar_outlined
                    : Icons.menu_open_outlined,
                desktop: true,
              ),
            if (width >= 880) ...[
              const SizedBox(width: 3),
              if (!integrated) ...[
                Image.asset(
                  'assets/axis_mark.png',
                  width: 20,
                  height: 20,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) =>
                      Icon(Icons.hub_outlined, size: 18, color: colors.primary),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                'Axis',
                style: type.titleSmall?.copyWith(fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Row(
                children: [
                  Flexible(child: _connectionStatus(quiet: compactChrome)),
                  if (desktop && !composerRoute) ...[
                    const SizedBox(width: 9),
                    Container(
                      width: 1,
                      height: 14,
                      color: colors.outlineVariant,
                    ),
                    const SizedBox(width: 9),
                    Flexible(flex: 2, child: _demoMode(shortChrome: false)),
                  ],
                ],
              ),
            ),
            if (!desktop && !composerRoute) ...[
              const SizedBox(width: 7),
              if (constrainedPhone)
                Flexible(
                  flex: 2,
                  child: _demoMode(
                    shortChrome: shortChrome,
                    narrowPhone: !integrated,
                  ),
                )
              else
                _demoMode(shortChrome: shortChrome),
            ],
            const SizedBox(width: 7),
            if (desktop && !wide)
              compactIcon(
                tooltip: tr('显示会话', 'Show chat'),
                action: () => selectTab(1),
                icon: Icons.chat_outlined,
                desktop: true,
              ),
            if (desktop)
              if (integrated)
                _desktopApprovalControl(wide)
              else
                Semantics(
                  selected: wide ? rightOpen : tab == 2,
                  label: !widget.fresh
                      ? tr(
                          '审批待核实，上次已知 $pendingCount 条',
                          'Approval status unconfirmed, $pendingCount last known',
                        )
                      : null,
                  child: Tooltip(
                    message: !widget.fresh
                        ? tr(
                            '审批状态待核实 · 上次已知 $pendingCount 条 · 点击查看面板',
                            'Approval status unconfirmed · $pendingCount last known · Open panel',
                          )
                        : (wide ? rightOpen : tab == 2)
                        ? tr('隐藏审批面板', 'Hide approvals')
                        : tr('显示审批面板', 'Show approvals'),
                    child: TextButton.icon(
                      key: const ValueKey('axis-workspace-approval-toggle'),
                      style: compactTextStyle(desktop: true).copyWith(
                        backgroundColor: WidgetStatePropertyAll(
                          widget.fresh && pendingCount > 0
                              ? colors.tertiaryContainer
                              : (wide ? rightOpen : tab == 2)
                              ? colors.surfaceContainerHigh
                              : Colors.transparent,
                        ),
                        foregroundColor: WidgetStatePropertyAll(
                          widget.fresh && pendingCount > 0
                              ? colors.onTertiaryContainer
                              : colors.onSurfaceVariant,
                        ),
                      ),
                      onPressed: () => _toggleRight(wide),
                      icon: Icon(
                        widget.fresh ? Icons.rule : Icons.help_outline,
                        size: 17,
                      ),
                      label: Text('${tr('审批', 'Approvals')} ($pendingCount)'),
                    ),
                  ),
                ),
            if (wide) ...[
              const SizedBox(width: 4),
              Container(width: 1, height: 18, color: colors.outlineVariant),
              const SizedBox(width: 4),
            ],
            if (!widget.fresh && widget.onRecoverHost != null)
              compactIcon(
                tooltip: tr('恢复本地主机', 'Recover local host'),
                action: widget.onRecoverHost,
                icon: Icons.power_settings_new,
                desktop: compactChrome,
              ),
            compactIcon(
              tooltip: tr('刷新主机', 'Refresh host'),
              action: widget.busy ? null : widget.onRefresh,
              icon: Icons.refresh,
              desktop: compactChrome,
            ),
            if (widget.onExportConversation != null)
              PopupMenuButton<String>(
                key: const ValueKey('axis-workspace-more-menu'),
                tooltip: tr('更多操作', 'More actions'),
                padding: integrated ? EdgeInsets.zero : const EdgeInsets.all(6),
                style: menuIconStyle,
                icon: const Icon(Icons.more_horiz, size: 20),
                onOpened: () {
                  // A menu may remain open while a newer snapshot arrives.
                  // Export only the exact session/scope offered at opening.
                  _exportMenuBinding = canExportConversation
                      ? (session: selected!, scope: widget.historyScope)
                      : null;
                },
                onCanceled: () => _exportMenuBinding = null,
                onSelected: (value) {
                  final exportBinding = _exportMenuBinding;
                  _exportMenuBinding = null;
                  if (value == 'export-conversation') {
                    if (mounted &&
                        canExportConversation &&
                        exportBinding != null &&
                        exportBinding.session == selected &&
                        exportBinding.scope == widget.historyScope) {
                      widget.onExportConversation?.call();
                    }
                    return;
                  }
                },
                itemBuilder: (_) => [
                  if (widget.onExportConversation != null)
                    PopupMenuItem<String>(
                      key: const ValueKey('axis-workspace-export-item'),
                      value: 'export-conversation',
                      enabled: canExportConversation,
                      child: Tooltip(
                        message: tr('导出当前会话', 'Export current conversation'),
                        excludeFromSemantics: true,
                        child: Row(
                          children: [
                            const Icon(Icons.download_outlined, size: 17),
                            const SizedBox(width: 10),
                            Flexible(
                              child: Text(
                                tr('导出当前会话', 'Export current conversation'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (busy)
                    PopupMenuItem(
                      enabled: false,
                      child: Text(
                        tr('请先处理原请求', 'Resolve the retained request first'),
                      ),
                    ),
                ],
              ),
            if (widget.onPreferences != null && !bottomSettings)
              compactIcon(
                key: const ValueKey('axis-workspace-mobile-settings'),
                tooltip: tr('设置 (⌘,)', 'Settings (⌘,)'),
                action: widget.onPreferences,
                icon: Icons.settings_outlined,
                desktop: compactChrome,
              ),
          ],
        ),
      ),
    );
  }

  Widget bindingMismatchNotice() {
    final exists = sessions.any((s) => s['id'] == boundSession);
    return Material(
      color: colors.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                exists
                    ? tr(
                        '原请求绑定另一个会话，不会转发。',
                        'The retained request belongs to another conversation.',
                      )
                    : tr(
                        '原会话不在当前列表。请刷新主机，原请求不会转发。',
                        'Original conversation is not listed. Refresh; the request will not be reassigned.',
                      ),
                style: type.bodySmall?.copyWith(color: colors.error),
              ),
            ),
            if (exists)
              TextButton(
                onPressed: can ? returnToBoundSession : null,
                child: Text(tr('回到原会话', 'Return to original chat')),
              ),
          ],
        ),
      ),
    );
  }

  // Smaller Mac windows still use desktop affordances. Do not conflate a
  // retained approval count with a live pending count after sync is lost.
  Widget _compactMacNavigation() {
    final approvalLabel = widget.fresh
        ? tr('审批 · 待处理 $pendingCount 条', 'Approvals · $pendingCount pending')
        : tr(
            '审批状态待核实 · 上次已知 $pendingCount 条',
            'Approval status unconfirmed · $pendingCount last known',
          );
    Widget item(int index, String key, String label, IconData icon) {
      final active = tab == index;
      return Semantics(
        selected: active,
        child: IconButton(
          key: ValueKey('axis-native-compact-$key'),
          tooltip: label,
          onPressed: () => selectTab(index),
          style: IconButton.styleFrom(
            fixedSize: const Size(40, 32),
            minimumSize: const Size(40, 32),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            backgroundColor: active ? colors.surfaceContainerHigh : null,
            foregroundColor: active
                ? colors.onSurface
                : colors.onSurfaceVariant,
          ),
          icon: index == 2 && widget.fresh && pendingCount > 0
              ? ExcludeSemantics(
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Icon(icon, size: 18),
                      Positioned(
                        right: -3,
                        top: -2,
                        child: Container(
                          key: const ValueKey(
                            'axis-native-compact-pending-dot',
                          ),
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: colors.tertiary,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              : Icon(icon, size: 18),
        ),
      );
    }

    return Material(
      key: const ValueKey('axis-native-compact-navigation'),
      color: chromeSurface,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            item(
              0,
              'projects',
              tr('项目与会话 · 搜索 (⌘F)', 'Projects & chats · Search (⌘F)'),
              Icons.folder_outlined,
            ),
            const SizedBox(width: 4),
            item(1, 'chat', tr('会话', 'Chat'), Icons.chat_bubble_outline),
            const SizedBox(width: 4),
            item(
              2,
              'approvals',
              approvalLabel,
              widget.fresh ? Icons.rule : Icons.help_outline,
            ),
          ],
        ),
      ),
    );
  }

  Widget mobileBar() => NavigationBar(
    height: 62,
    selectedIndex: tab,
    onDestinationSelected: selectTab,
    destinations: [
      NavigationDestination(
        icon: const Icon(Icons.folder_outlined),
        selectedIcon: const Icon(Icons.folder),
        label: tr('项目', 'Projects'),
      ),
      NavigationDestination(
        icon: const Icon(Icons.chat_bubble_outline),
        selectedIcon: const Icon(Icons.chat_bubble),
        label: tr('会话', 'Chat'),
      ),
      NavigationDestination(
        icon: pendingCount > 0
            ? Stack(
                clipBehavior: Clip.none,
                children: [
                  const Icon(Icons.rule),
                  Positioned(
                    right: -13,
                    top: -7,
                    child: countBadge(pendingCount),
                  ),
                ],
              )
            : const Icon(Icons.rule),
        label: tr('审批', 'Approvals'),
      ),
    ],
  );

  Widget _splitter(WorkspacePane pane, WorkspaceGeometry geometry) {
    final projects = pane == WorkspacePane.projects;
    final width = projects ? geometry.leftWidth : geometry.rightWidth;
    final centerSurface = !geometry.wide && tab == 2 && !_focusMode
        ? chromeSurface
        : colors.surface;
    double? projectedWidth(double delta) {
      final next = _layout.resize(pane, delta, geometry);
      if (next == _layout) return null;
      final resolved = _presentationLayout(next)
          .resolve(geometry.viewportWidth, focus: _focusMode);
      return projects ? resolved.leftWidth : resolved.rightWidth;
    }

    return _WorkspaceDivider(
      key: ValueKey(
        projects ? 'axis-projects-divider' : 'axis-approvals-divider',
      ),
      leftSide: projects,
      leadingColor: projects ? chromeSurface : centerSurface,
      trailingColor: projects ? centerSurface : chromeSurface,
      label: projects
          ? tr('调整项目栏宽度', 'Resize project sidebar')
          : tr('调整审批栏宽度', 'Resize approval sidebar'),
      hint: tr(
        '拖动调整，双击还原，方向键微调',
        'Drag to resize, double-click to reset, arrow keys to adjust',
      ),
      width: width,
      increasedWidth: projectedWidth(16),
      decreasedWidth: projectedWidth(-16),
      onStart: _beginResize,
      onDelta: (delta) => _resize(pane, delta, geometry.viewportWidth),
      onStep: (delta) =>
          _resize(pane, delta, geometry.viewportWidth, save: true),
      onEnd: () => _endResize(),
      onCancel: () => _endResize(cancelled: true),
      onReset: () => _resetPaneWidth(pane),
    );
  }

  Widget _desktopWorkspace(
    WorkspaceGeometry geometry, {
    required bool composerRoute,
  }) {
    final showReview = !geometry.wide && tab == 2 && !_focusMode;
    return Row(
      children: [
        if (geometry.showLeft) ...[
          SizedBox(
            key: const ValueKey('axis-projects-pane'),
            width: geometry.leftWidth,
            child: nav(desktop: true),
          ),
          _splitter(WorkspacePane.projects, geometry),
        ],
        // Keys keep the central message/composer subtree stable when either
        // sibling is removed, inserted or resized.
        Expanded(
          key: const ValueKey('axis-central-slot'),
          child: showReview
              ? KeyedSubtree(
                  key: const ValueKey('axis-approvals-pane'),
                  child: approvals(desktop: true),
                )
              : KeyedSubtree(
                  key: const ValueKey('axis-chat-pane'),
                  child: conversation(
                    desktop: true,
                    composerRoute: composerRoute,
                  ),
                ),
        ),
        if (geometry.showRight) ...[
          _splitter(WorkspacePane.approvals, geometry),
          SizedBox(
            key: const ValueKey('axis-approvals-pane'),
            width: geometry.rightWidth,
            child: approvals(desktop: true),
          ),
        ],
      ],
    );
  }

  Widget _bottomUtilities({
    required bool showSettings,
    required bool showModel,
  }) {
    return Material(
      key: const ValueKey('axis-workspace-bottom-utilities'),
      color: colors.surfaceContainerLow,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Divider(height: 1),
          Row(
            children: [
              if (showSettings) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: compactIcon(
                    key: const ValueKey('axis-workspace-bottom-settings'),
                    tooltip: tr('设置 (⌘,)', 'Settings (⌘,)'),
                    action: widget.onPreferences,
                    icon: Icons.settings_outlined,
                    desktop: true,
                    color: colors.onSurfaceVariant,
                    iconSize: 16,
                  ),
                ),
                if (showModel)
                  Container(width: 1, height: 16, color: colors.outlineVariant),
              ],
              if (widget.integratedMacChrome &&
                  showConversation &&
                  sessionBindingMatches &&
                  widget.onLocalProjectPreview != null)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  child: compactIcon(
                    key: const ValueKey('axis-local-project-preview'),
                    tooltip: tr(
                      '本机文件预览（只读，仅本次，不绑定项目）',
                      'Local file preview (read-only, this visit, no project binding)',
                    ),
                    action: widget.onLocalProjectPreview,
                    icon: Icons.folder_open_outlined,
                    desktop: true,
                    color: colors.onSurfaceVariant,
                    iconSize: 16,
                  ),
                ),
              if (showModel)
                Expanded(
                  child: LocalModelStatusBar(
                    controller: widget.localModelStatus!,
                    english: widget.english,
                    drawDivider: false,
                    onModelPreferences: widget.onModelPreferences,
                  ),
                )
              else
                const Spacer(),
            ],
          ),
        ],
      ),
    );
  }

  KeyEventResult _workspaceKeyEvent(FocusNode node, KeyEvent event) {
    if (ModalRoute.of(context)?.isCurrent != true || event.synthesized) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) _markFirstUseEngaged();
    final keyboard = HardwareKeyboard.instance;
    final fieldValue = _workspaceEditorValue;
    if (textInputOwnsComposition(
      fieldValue,
      event,
      keyboard.logicalKeysPressed,
    )) {
      return KeyEventResult.ignored;
    }
    bool sendReady() {
      final body = composer.text.trim();
      return composerFocus.hasFocus &&
          canSendMessage &&
          showConversation &&
          sessionBindingMatches &&
          pendingApproval == null &&
          pendingCreate == null &&
          (widget.candidateMode
              ? messageBodyValid(body)
              : (unsent != null || (body.isNotEmpty && body.length <= 2000)));
    }

    if (_supportsShiftSend &&
        composerFocus.hasFocus &&
        (const SingleActivator(
              LogicalKeyboardKey.enter,
              shift: true,
              includeRepeats: true,
            ).accepts(event, keyboard) ||
            const SingleActivator(
              LogicalKeyboardKey.numpadEnter,
              shift: true,
              includeRepeats: true,
            ).accepts(event, keyboard))) {
      // Explicit alternate send. No duplicate/repeat and no fallback newline
      // when the send is locked, empty or otherwise unavailable. IME handled
      // above and plain Return remains the editor's newline.
      if (event is KeyDownEvent && sendReady()) unawaited(send());
      return KeyEventResult.handled;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    // Layout shortcuts are app-local, not global, and never steal a text
    // editor or IME composition. Existing direct pane controls remain.
    if (!composerFocus.hasFocus &&
        !searchFocus.hasFocus &&
        _settingsSnapshot().layoutAvailable) {
      for (final (key, setting) in [
        (LogicalKeyboardKey.digit1, WorkspaceLayoutSetting.projects),
        (LogicalKeyboardKey.digit2, WorkspaceLayoutSetting.approvals),
        (LogicalKeyboardKey.digit3, WorkspaceLayoutSetting.focus),
      ]) {
        if (SingleActivator(
          key,
          meta: true,
          alt: true,
          includeRepeats: false,
        ).accepts(event, keyboard)) {
          _applyLayoutSetting(setting);
          return KeyEventResult.handled;
        }
      }
    }
    if (searchFocus.hasFocus &&
        searchController.text.isNotEmpty &&
        const SingleActivator(
          LogicalKeyboardKey.escape,
          includeRepeats: false,
        ).accepts(event, keyboard)) {
      clearSearch(keepFocus: true);
      return KeyEventResult.handled;
    }
    if (searchFocus.hasFocus &&
        (const SingleActivator(
              LogicalKeyboardKey.enter,
              includeRepeats: false,
            ).accepts(event, keyboard) ||
            const SingleActivator(
              LogicalKeyboardKey.numpadEnter,
              includeRepeats: false,
            ).accepts(event, keyboard))) {
      final target = _uniqueSearchSession;
      if (target != null) {
        chooseSession(target);
        clearSearch();
        searchFocus.unfocus();
        return KeyEventResult.handled;
      }
    }
    if (const SingleActivator(
      LogicalKeyboardKey.keyF,
      meta: true,
      includeRepeats: false,
    ).accepts(event, keyboard)) {
      focusSearch();
      return KeyEventResult.handled;
    }
    if (sendReady() &&
        const SingleActivator(
          LogicalKeyboardKey.enter,
          meta: true,
          includeRepeats: false,
        ).accepts(event, keyboard)) {
      unawaited(send());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => _markFirstUseEngaged(),
    onPointerSignal: (_) => _markFirstUseEngaged(),
    onPointerPanZoomStart: (_) => _markFirstUseEngaged(),
    child: Focus(
      autofocus: true,
      onKeyEvent: _workspaceKeyEvent,
      child: PageStorage(
        bucket: _layoutPages,
        child: LayoutBuilder(
          builder: (ctx, c) {
            // The toolbar and pane layout use the same actual allocated width,
            // not screen size (which may be larger than this workbench).
            _settingsWidth = c.maxWidth;
            final settings = widget.workspaceSettings;
            if (settings != null) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && widget.workspaceSettings == settings) {
                  settings.refresh(this);
                }
              });
            }
            final geometry = _presentationLayout(_layout)
                .resolve(c.maxWidth, focus: _focusMode);
            final noKeyboard = MediaQuery.viewInsetsOf(context).bottom == 0;
            final desktopUtilities =
                geometry.desktop || widget.integratedMacChrome;
            final bottomSettings =
                desktopUtilities && widget.onPreferences != null && noKeyboard;
            final showModel =
                widget.localModelStatus != null &&
                widget.integratedMacChrome &&
                noKeyboard;
            final chatVisible = geometry.desktop
                ? geometry.wide || tab != 2 || _focusMode
                : tab == 1;
            // On roomy desktop chat the actual route belongs beside Send;
            // otherwise the compact top indication remains visible instead.
            final composerRoute =
                desktopUtilities &&
                chatVisible &&
                showConversation &&
                sessionBindingMatches &&
                noKeyboard &&
                c.maxHeight >= (geometry.desktop ? 480 : 560);
            return Column(
              children: [
                top(
                  c.maxWidth,
                  composerRoute: composerRoute,
                  bottomSettings: bottomSettings,
                ),
                if (!sessionBindingMatches) bindingMismatchNotice(),
                if (!geometry.desktop && !widget.integratedMacChrome)
                  const Divider(height: 1),
                Expanded(
                  child: geometry.desktop
                      ? _desktopWorkspace(
                          geometry,
                          composerRoute: composerRoute,
                        )
                      : Column(
                          children: [
                            Expanded(
                              child: switch (tab) {
                                0 => nav(desktop: false),
                                2 => approvals(desktop: false),
                                _ => conversation(
                                  desktop: false,
                                  composerRoute: composerRoute,
                                ),
                              },
                            ),
                            if (MediaQuery.viewInsetsOf(context).bottom == 0)
                              widget.integratedMacChrome
                                  ? _compactMacNavigation()
                                  : mobileBar(),
                          ],
                        ),
                ),
                if (bottomSettings || showModel)
                  _bottomUtilities(
                    showSettings: bottomSettings,
                    showModel: showModel,
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );
}

enum _WorkspaceLayoutAction { focus, reset }

final class _ResizeIntent extends Intent {
  const _ResizeIntent(this.direction);
  final int direction;
}

// The visual separator stays one pixel wide; the interaction area is wider
// and offers a real keyboard/assistive-technology resizing equivalent.
class _WorkspaceDivider extends StatefulWidget {
  const _WorkspaceDivider({
    super.key,
    required this.leftSide,
    required this.leadingColor,
    required this.trailingColor,
    required this.label,
    required this.hint,
    required this.width,
    required this.increasedWidth,
    required this.decreasedWidth,
    required this.onStart,
    required this.onDelta,
    required this.onStep,
    required this.onEnd,
    required this.onCancel,
    required this.onReset,
  });
  final bool leftSide;
  final Color leadingColor, trailingColor;
  final String label, hint;
  final double width;
  final double? increasedWidth, decreasedWidth;
  final VoidCallback onStart, onEnd, onCancel, onReset;
  final ValueChanged<double> onDelta, onStep;

  @override
  State<_WorkspaceDivider> createState() => _WorkspaceDividerState();
}

class _WorkspaceDividerState extends State<_WorkspaceDivider> {
  final _focus = FocusNode();
  bool _hover = false, _keyboardFocus = false, _dragging = false;
  int? _pressedPointer;
  Offset? _pressedAt;
  bool _pointerMoved = false;
  double widthDelta(double pointerDelta) =>
      widget.leftSide ? pointerDelta : -pointerDelta;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final active = _hover || _keyboardFocus || _dragging;
    return SizedBox(
      width: WorkspaceLayout.divider,
      height: double.infinity,
      child: FocusableActionDetector(
        focusNode: _focus,
        mouseCursor: SystemMouseCursors.resizeColumn,
        onShowHoverHighlight: (value) => setState(() => _hover = value),
        onShowFocusHighlight: (value) => setState(() => _keyboardFocus = value),
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.arrowLeft): _ResizeIntent(-1),
          SingleActivator(LogicalKeyboardKey.arrowRight): _ResizeIntent(1),
        },
        actions: {
          _ResizeIntent: CallbackAction<_ResizeIntent>(
            onInvoke: (intent) {
              widget.onStep(widthDelta(intent.direction * 16.0));
              return null;
            },
          ),
        },
        child: Semantics(
          label: widget.label,
          slider: true,
          value: '${widget.width.round()} px',
          increasedValue: widget.increasedWidth == null
              ? null
              : '${widget.increasedWidth!.round()} px',
          decreasedValue: widget.decreasedWidth == null
              ? null
              : '${widget.decreasedWidth!.round()} px',
          onIncrease: widget.increasedWidth != null
              ? () => widget.onStep(16)
              : null,
          onDecrease: widget.decreasedWidth != null
              ? () => widget.onStep(-16)
              : null,
          child: Tooltip(
            message: widget.hint,
            excludeFromSemantics: true,
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: (event) {
                _pressedPointer = event.pointer;
                _pressedAt = event.position;
                _pointerMoved = false;
              },
              onPointerMove: (event) {
                final start = _pressedAt;
                if (event.pointer == _pressedPointer &&
                    start != null &&
                    (event.position - start).distance > 3) {
                  _pointerMoved = true;
                }
              },
              onPointerUp: (event) {
                // Focus on a genuine single click before the double-click
                // recognizer's timeout, but do not steal editor focus on drag.
                if (event.pointer == _pressedPointer && !_pointerMoved) {
                  _focus.requestFocus();
                }
                _pressedPointer = null;
                _pressedAt = null;
              },
              onPointerCancel: (_) {
                _pressedPointer = null;
                _pressedAt = null;
              },
              child: GestureDetector(
                excludeFromSemantics: true,
                behavior: HitTestBehavior.opaque,
                onDoubleTap: widget.onReset,
                onHorizontalDragStart: (_) {
                  setState(() => _dragging = true);
                  widget.onStart();
                },
                onHorizontalDragUpdate: (details) =>
                    widget.onDelta(widthDelta(details.delta.dx)),
                onHorizontalDragEnd: (_) {
                  setState(() => _dragging = false);
                  widget.onEnd();
                },
                onHorizontalDragCancel: () {
                  setState(() => _dragging = false);
                  widget.onCancel();
                },
                // Two flat halves continue the adjacent pane surfaces. The
                // entire 8px resize target remains active, but only its
                // center reads as a separator instead of a white/dark gap.
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: ColoredBox(color: widget.leadingColor)),
                        Expanded(
                          child: ColoredBox(color: widget.trailingColor),
                        ),
                      ],
                    ),
                    Center(
                      child: ColoredBox(
                        color: active ? colors.primary : colors.outlineVariant,
                        child: SizedBox(
                          width: active ? 2 : 1,
                          height: double.infinity,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.title,
    required this.hint,
    required this.english,
    required this.initialValue,
  });
  final String title, hint, initialValue;
  final bool english;
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final controller = TextEditingController(text: widget.initialValue);
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: controller,
      autofocus: true,
      maxLength: 80,
      decoration: InputDecoration(hintText: widget.hint),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(widget.english ? 'Cancel' : '取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, controller.text.trim()),
        child: Text(widget.english ? 'Create' : '创建'),
      ),
    ],
  );
}
