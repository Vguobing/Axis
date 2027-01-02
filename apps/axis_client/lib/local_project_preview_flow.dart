import 'package:flutter/services.dart';

bool validLocalPreviewHandle(String value) =>
    RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
        .stringMatch(value) ==
    value;

bool validLocalProjectUuid(String value) =>
    RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
    ).stringMatch(value) ==
    value;

enum LocalProjectPreviewOutcome { closed, cancelled, changed, failed }

/// Native results contain only a handle or a fixed state. Paths, directory
/// entries and text never cross Flutter's method channel.
final class NativeLocalProjectPreview {
  const NativeLocalProjectPreview();
  static const channel = MethodChannel('axis/local-project-preview-v1');
  // The method channel owns one native chooser/sheet and one verification
  // handler across all Dart callers. Keep exclusive ownership through cleanup.
  static bool _openInProgress = false;
  static bool _cleanupUncertain = false;
  static int _pendingCancellations = 0;
  Future<bool> availability() async {
    try {
      final value = await channel
          .invokeMethod<Object?>('availability')
          .timeout(const Duration(seconds: 3));
      return value is Map && value.length == 1 && value['available'] == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _cancelNative({required bool settlesBarrier}) async {
    _pendingCancellations++;
    var confirmed = false;
    try {
      // Only the native nil reply confirms that the chooser and lease were
      // revoked. Errors or unexpected responses leave cleanup uncertain.
      confirmed = await channel.invokeMethod<Object?>('cancelAll') == null;
    } catch (_) {
      // A lost response is not evidence that no native sheet remains.
    } finally {
      if (settlesBarrier) _cleanupUncertain = !confirmed;
      _pendingCancellations--;
    }
    return confirmed;
  }

  Future<void> cancelAll() async {
    // A cancellation issued during an open is not its final cleanup proof.
    // Only the owning open or a new cancellation outside any open may settle
    // the barrier. Keep all pending cancellations out of the next visit.
    await _cancelNative(settlesBarrier: !_openInProgress);
  }

  Future<LocalProjectPreviewOutcome> open({
    required bool english,
    required bool Function() isCurrent,
    required Future<bool> Function() verifyCurrent,
    Map<String, Object>? qaScope,
  }) async {
    // A competing caller must not install/clear another verification handler
    // or cancel another caller's sheet, even if native rejects its chooser.
    if (_openInProgress || _cleanupUncertain || _pendingCancellations != 0) {
      return LocalProjectPreviewOutcome.failed;
    }
    _openInProgress = true;
    var cleanupConfirmed = false;
    late LocalProjectPreviewOutcome outcome;
    try {
      outcome = await _openOwned(
        english: english,
        isCurrent: isCurrent,
        verifyCurrent: verifyCurrent,
        qaScope: qaScope,
      );
    } finally {
      try {
        channel.setMethodCallHandler(null);
      } finally {
        try {
          cleanupConfirmed = await _cancelNative(settlesBarrier: true);
        } finally {
          _openInProgress = false;
        }
      }
    }
    return cleanupConfirmed ? outcome : LocalProjectPreviewOutcome.failed;
  }

  Future<LocalProjectPreviewOutcome> _openOwned({
    required bool english,
    required bool Function() isCurrent,
    required Future<bool> Function() verifyCurrent,
    Map<String, Object>? qaScope,
  }) async {
    Future<bool> verified() async {
      try {
        return isCurrent() && await verifyCurrent() && isCurrent();
      } catch (_) {
        return false;
      }
    }

    try {
      if (!await verified()) return LocalProjectPreviewOutcome.changed;
      final chosen = await channel.invokeMethod<Object?>('choose', {
        'english': english,
        'qaScope': ?qaScope,
      });
      if (!isCurrent()) return LocalProjectPreviewOutcome.changed;
      if (chosen == null) return LocalProjectPreviewOutcome.cancelled;
      if (chosen is! Map ||
          chosen.length != 1 ||
          chosen['handle'] is! String ||
          !validLocalPreviewHandle(chosen['handle'] as String)) {
        return LocalProjectPreviewOutcome.failed;
      }
      final handle = chosen['handle'] as String;
      if (!await verified()) return LocalProjectPreviewOutcome.changed;
      // The actual native sheet asks for a new proof before and after each
      // bounded list/read. No user-selected file or content is a parameter.
      channel.setMethodCallHandler((call) async {
        final args = call.arguments;
        if (call.method != 'verifyCurrent' ||
            args is! Map ||
            args.length != 1 ||
            args['handle'] != handle) {
          return false;
        }
        return verified();
      });
      final shown = await channel.invokeMethod<Object?>('show', {
        'handle': handle,
      });
      if (!isCurrent()) return LocalProjectPreviewOutcome.changed;
      if (shown is! Map || shown.length != 1) {
        return LocalProjectPreviewOutcome.failed;
      }
      return switch (shown['state']) {
        'closed' => LocalProjectPreviewOutcome.closed,
        'changed' => LocalProjectPreviewOutcome.changed,
        _ => LocalProjectPreviewOutcome.failed,
      };
    } catch (_) {
      return isCurrent()
          ? LocalProjectPreviewOutcome.failed
          : LocalProjectPreviewOutcome.changed;
    }
  }
}
