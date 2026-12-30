import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// Only presentation / navigation actions, never permission or host mutations.
enum WorkspaceLayoutSetting { projects, approvals, focus, reset }

enum WorkspaceSettingsDestination { devices, developer }

typedef WorkspaceSettingsSnapshot = ({
  Object? scope,
  bool layoutAvailable,
  bool sidebarsAvailable,
  bool projectsVisible,
  bool approvalsVisible,
  bool focusActive,
  bool layoutStorageFailed,
  bool devicesVisible,
  bool devicesEnabled,
  bool developerVisible,
  bool developerEnabled,
});

final class WorkspaceSettingsLaunch {
  const WorkspaceSettingsLaunch._(this.owner, this.scope, this.destination);
  final Object owner;
  final Object? scope;
  final WorkspaceSettingsDestination destination;
}

/// Workbench owns its actions. The settings route can inspect current view
/// state, mutate non-sensitive layout, and request a later explicit navigation.
/// It never gains direct access to the host or retained request state.
class WorkspaceSettingsController extends ChangeNotifier {
  Object? _owner;
  WorkspaceSettingsSnapshot Function()? _read;
  ValueChanged<WorkspaceLayoutSetting>? _layout;
  ValueChanged<WorkspaceSettingsDestination>? _launch;
  WorkspaceSettingsSnapshot? _last;
  WorkspaceSettingsLaunch? _pendingLaunch;
  bool _disposed = false;
  WorkspaceSettingsSnapshot? get snapshot => _disposed ? null : _read?.call();

  void attach(
    Object owner,
    WorkspaceSettingsSnapshot Function() read,
    ValueChanged<WorkspaceLayoutSetting> layout,
    ValueChanged<WorkspaceSettingsDestination> launch,
  ) {
    if (_disposed) return;
    if (!identical(owner, _owner)) _pendingLaunch = null;
    _owner = owner;
    _read = read;
    _layout = layout;
    _launch = launch;
  }

  /// Invoke after a frame, not from inside a descendant build.
  void refresh(Object owner) {
    if (_disposed || !identical(owner, _owner)) return;
    final next = snapshot;
    if (next != _last) {
      _last = next;
      notifyListeners();
    }
  }

  void detach(Object owner) {
    if (_disposed || !identical(owner, _owner)) return;
    _owner = null;
    _read = null;
    _layout = null;
    _launch = null;
    _last = null;
    _pendingLaunch = null;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!_disposed && _owner == null) notifyListeners();
    });
  }

  void layout(WorkspaceLayoutSetting action) {
    final current = snapshot;
    if (current == null || !current.layoutAvailable) return;
    if ((action == WorkspaceLayoutSetting.projects ||
            action == WorkspaceLayoutSetting.approvals) &&
        !current.sidebarsAvailable) {
      return;
    }
    _layout?.call(action);
  }

  bool _enabled(
    WorkspaceSettingsSnapshot current,
    WorkspaceSettingsDestination destination,
  ) => switch (destination) {
    WorkspaceSettingsDestination.devices =>
      current.devicesVisible && current.devicesEnabled,
    WorkspaceSettingsDestination.developer =>
      current.developerVisible && current.developerEnabled,
  };

  WorkspaceSettingsLaunch? prepare(WorkspaceSettingsDestination destination) {
    final current = snapshot, owner = _owner;
    if (current == null || owner == null || !_enabled(current, destination)) {
      return null;
    }
    return _pendingLaunch = WorkspaceSettingsLaunch._(
      owner,
      current.scope,
      destination,
    );
  }

  /// Called only when the settings dialog has closed, rechecking exact owner,
  /// current scope and current action gate. No automatic opening on refresh.
  bool launch(WorkspaceSettingsLaunch request) {
    if (!identical(request, _pendingLaunch)) return false;
    _pendingLaunch = null;
    final current = snapshot;
    if (current == null ||
        !identical(request.owner, _owner) ||
        request.scope != current.scope ||
        !_enabled(current, request.destination)) {
      return false;
    }
    _launch?.call(request.destination);
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    _pendingLaunch = null;
    _owner = null;
    _read = null;
    _layout = null;
    _launch = null;
    super.dispose();
  }
}
