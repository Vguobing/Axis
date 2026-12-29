import 'dart:math' as math;

import 'package:flutter/services.dart';

enum WorkspacePane { projects, approvals }

// Non-sensitive local presentation preferences, not part of host state.
final class WorkspaceLayout {
  static const double minLeft = 200, maxLeft = 420;
  static const double minRight = 250, maxRight = 480;
  static const double minChat = 380, divider = 8;
  static const double desktopBreakpoint = 720, wideBreakpoint = 1050;
  static const defaults = WorkspaceLayout._(238, 300, true, true);

  factory WorkspaceLayout({
    double leftWidth = 238,
    double rightWidth = 300,
    bool leftOpen = true,
    bool rightOpen = true,
  }) {
    if (!leftWidth.isFinite ||
        !rightWidth.isFinite ||
        leftWidth < minLeft ||
        leftWidth > maxLeft ||
        rightWidth < minRight ||
        rightWidth > maxRight) {
      throw const FormatException('Invalid workspace presentation widths');
    }
    return WorkspaceLayout._(leftWidth, rightWidth, leftOpen, rightOpen);
  }

  const WorkspaceLayout._(
    this.leftWidth,
    this.rightWidth,
    this.leftOpen,
    this.rightOpen,
  );

  final double leftWidth, rightWidth;
  final bool leftOpen, rightOpen;

  factory WorkspaceLayout.fromMap(Map<Object?, Object?> map) {
    if (map.length != 5 ||
        !map.keys.every(
          const {
            'version',
            'leftWidth',
            'rightWidth',
            'leftOpen',
            'rightOpen',
          }.contains,
        ) ||
        map['version'] is! int ||
        map['version'] != 1 ||
        map['leftWidth'] is! num ||
        map['rightWidth'] is! num ||
        map['leftOpen'] is! bool ||
        map['rightOpen'] is! bool) {
      throw const FormatException('Invalid workspace presentation preferences');
    }
    return WorkspaceLayout(
      leftWidth: (map['leftWidth'] as num).toDouble(),
      rightWidth: (map['rightWidth'] as num).toDouble(),
      leftOpen: map['leftOpen'] as bool,
      rightOpen: map['rightOpen'] as bool,
    );
  }

  Map<String, Object> toMap() => {
    'version': 1,
    'leftWidth': leftWidth,
    'rightWidth': rightWidth,
    'leftOpen': leftOpen,
    'rightOpen': rightOpen,
  };

  WorkspaceLayout copyWith({
    double? leftWidth,
    double? rightWidth,
    bool? leftOpen,
    bool? rightOpen,
  }) => WorkspaceLayout(
    leftWidth: leftWidth ?? this.leftWidth,
    rightWidth: rightWidth ?? this.rightWidth,
    leftOpen: leftOpen ?? this.leftOpen,
    rightOpen: rightOpen ?? this.rightOpen,
  );

  // Window size is an independent observation. Resolving an effective
  // layout never changes the user's stored preferred widths/open flags.
  WorkspaceGeometry resolve(double width, {bool focus = false}) {
    final desktop = width >= desktopBreakpoint;
    final wide = width >= wideBreakpoint;
    final left = desktop && leftOpen && !focus;
    final right = wide && rightOpen && !focus;
    final handles = (left ? divider : 0.0) + (right ? divider : 0.0);
    final room = math.max(0.0, width - minChat - handles);
    var l = left ? leftWidth : 0.0;
    var r = right ? rightWidth : 0.0;
    final excess = math.max(0.0, l + r - room);
    if (excess > 0) {
      // Center retains its minimum. When a narrow window cannot show
      // both requested widths, shrink their available slack proportionally;
      // returning to a larger window restores the stored preferences.
      final leftSlack = left ? l - minLeft : 0.0;
      final rightSlack = right ? r - minRight : 0.0;
      final slack = leftSlack + rightSlack;
      if (slack > 0) {
        l -= math.min(leftSlack, excess * leftSlack / slack);
        r -= math.min(rightSlack, excess * rightSlack / slack);
      }
    }
    return WorkspaceGeometry(width, desktop, wide, l, r);
  }

  // delta is the requested pane-width change, rather than pointer direction.
  // An explicit resize starts from effective widths. It freezes the sibling's
  // current presentation width instead of unexpectedly moving the other
  // divider while the user drags. Pure window resizing never invokes this.
  WorkspaceLayout resize(
    WorkspacePane pane,
    double delta,
    WorkspaceGeometry geometry,
  ) {
    if (!delta.isFinite || delta == 0) return this;
    final left = geometry.showLeft;
    final right = geometry.showRight;
    final handles = (left ? divider : 0.0) + (right ? divider : 0.0);
    final room = geometry.viewportWidth - minChat - handles;
    if (pane == WorkspacePane.projects && left) {
      final limit = math.max(
        minLeft,
        math.min(maxLeft, room - geometry.rightWidth),
      );
      final next = (geometry.leftWidth + delta)
          .clamp(minLeft, limit)
          .toDouble();
      if ((next - geometry.leftWidth).abs() < 0.001) return this;
      return copyWith(
        leftWidth: next,
        rightWidth: right ? geometry.rightWidth : rightWidth,
      );
    }
    if (pane == WorkspacePane.approvals && right) {
      final limit = math.max(
        minRight,
        math.min(maxRight, room - geometry.leftWidth),
      );
      final next = (geometry.rightWidth + delta)
          .clamp(minRight, limit)
          .toDouble();
      if ((next - geometry.rightWidth).abs() < 0.001) return this;
      return copyWith(
        rightWidth: next,
        leftWidth: left ? geometry.leftWidth : leftWidth,
      );
    }
    return this;
  }

  @override
  bool operator ==(Object other) =>
      other is WorkspaceLayout &&
      other.leftWidth == leftWidth &&
      other.rightWidth == rightWidth &&
      other.leftOpen == leftOpen &&
      other.rightOpen == rightOpen;

  @override
  int get hashCode => Object.hash(leftWidth, rightWidth, leftOpen, rightOpen);
}

final class WorkspaceGeometry {
  const WorkspaceGeometry(
    this.viewportWidth,
    this.desktop,
    this.wide,
    this.leftWidth,
    this.rightWidth,
  );
  final double viewportWidth, leftWidth, rightWidth;
  final bool desktop, wide;

  bool get showLeft => leftWidth > 0;
  bool get showRight => rightWidth > 0;
  double get chatWidth =>
      viewportWidth -
      leftWidth -
      rightWidth -
      (showLeft ? WorkspaceLayout.divider : 0) -
      (showRight ? WorkspaceLayout.divider : 0);
}

abstract interface class WorkspaceLayoutStore {
  Future<WorkspaceLayout?> load();
  Future<void> save(WorkspaceLayout layout);
}

// The queue is not owned by a widget State: old writes must finish before a
// new workbench loads or resets preferences, even after the old State is gone.
final class _WorkspaceLayoutQueue {
  Future<void> _tail = Future.value();

  Future<T> run<T>(Future<T> Function() operation) {
    final next = _tail.then((_) => operation());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }
}

final _injectedQueues = Expando<_WorkspaceLayoutQueue>();

WorkspaceLayoutStore serializedWorkspaceLayoutStore(
  WorkspaceLayoutStore store,
) {
  if (store is NativeWorkspaceLayoutStore || store is _SerializedLayoutStore) {
    return store;
  }
  final queue = _injectedQueues[store] ??= _WorkspaceLayoutQueue();
  return _SerializedLayoutStore(store, queue);
}

final class _SerializedLayoutStore implements WorkspaceLayoutStore {
  const _SerializedLayoutStore(this.delegate, this.queue);
  final WorkspaceLayoutStore delegate;
  final _WorkspaceLayoutQueue queue;

  @override
  Future<WorkspaceLayout?> load() => queue.run(delegate.load);

  @override
  Future<void> save(WorkspaceLayout layout) =>
      queue.run(() => delegate.save(layout));
}

final class NativeWorkspaceLayoutStore implements WorkspaceLayoutStore {
  const NativeWorkspaceLayoutStore([
    this.channel = const MethodChannel('axis/workspace-layout'),
  ]);
  final MethodChannel channel;
  static final _nativeQueues = <String, _WorkspaceLayoutQueue>{};
  _WorkspaceLayoutQueue get _queue =>
      _nativeQueues.putIfAbsent(channel.name, _WorkspaceLayoutQueue.new);

  @override
  Future<WorkspaceLayout?> load() => _queue.run(() async {
    final value = await channel.invokeMethod<Object?>('load');
    if (value == null) return null;
    if (value is! Map) {
      throw const FormatException('Invalid workspace layout response');
    }
    return WorkspaceLayout.fromMap(Map<Object?, Object?>.from(value));
  });

  @override
  Future<void> save(WorkspaceLayout layout) => _queue.run(() async {
    if (await channel.invokeMethod<Object?>('save', layout.toMap()) != true) {
      throw const FormatException('Workspace layout save not confirmed');
    }
  });
}
