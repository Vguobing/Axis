// Dormant future UI coordinator: no automatic calls or visible controls.
// Native launch requires independently trusted native verifier + native
// human confirmation; no renderer-provided config, credential or verifier.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'axis_api.dart';
import 'native_model_qa.dart';

class NativeQAPlatform {
  final MethodChannel _channel;
  NativeQAPlatform({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('axis/native-model-qa');
  Future<String> _call(String method, Map<String, dynamic>? args) async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(method, args);
      final state = raw?['state'];
      if (raw?.length != 1 ||
          state is! String ||
          ![
            'available',
            'unavailable',
            'invalid',
            'cancelled',
            'expired',
            'scopeChanged',
            'alreadyUsed',
            'launchRequested',
            'launchUnknown',
          ].contains(state)) {
        return 'launchUnknown';
      }
      return state;
    } catch (_) {
      return method == 'launch' ? 'launchUnknown' : 'unavailable';
    }
  }

  Future<bool> authorizeFixture(
    NativeQABinding b, {
    required bool explicit,
  }) async {
    if (!explicit) return false;
    return await _call('authorizeFixture', {
          'scope': b.scope,
          'port': b.host.port,
        }) ==
        'available';
  }

  Future<bool> available(NativeQABinding b) async =>
      await _call('availability', {'scope': b.scope, 'port': b.host.port}) ==
      'available';
  Future<String> launch(NativeQATicket ticket) => _call('launch', {
    'scope': ticket.binding.scope,
    'port': ticket.binding.host.port,
    'ticket': ticket.toNative(),
  });
  Future<void> cancel() async {
    await _call('cancel', null);
  }
}

/// Caller supplies the current verified project/session predicate from its
/// own authoritative workspace view. This is a client-side stale-scope
/// fence; it does not grant native authorization. No route is triggered
/// by constructing this coordinator or by mere UI visibility.
class NativeQAFlow with WidgetsBindingObserver {
  final AxisApi api;
  final NativeQAPlatform platform;
  final NativeQABinding binding;
  final bool Function() scopeCurrent;
  int _generation = 0;
  bool _closed = false,
      _foreground = true,
      _active = false,
      _authorized = false,
      _possiblyPrepared = false;
  Future<Object?>? _pending;
  Future<void>? _invalidation;
  NativeQATicket? _ticket;
  NativeQAFlow({
    required this.api,
    required this.platform,
    required this.binding,
    required this.scopeCurrent,
  });
  bool get _current =>
      !_closed &&
      _foreground &&
      scopeCurrent() &&
      api.nativeQAHostScope == binding.host;

  Future<NativeQAResponse> _perform(
    NativeQAAction action, {
    required bool explicit,
  }) async {
    if (!_current ||
        _active ||
        (action != NativeQAAction.status && !explicit)) {
      throw const FormatException('Native QA scope unavailable');
    }
    _active = true;
    final gen = _generation;
    bool current() => gen == _generation && _current;
    try {
      // Only mutating launch workflow requires native available. Status and
      // exact cancellation are useful independently of native readiness.
      if (action == NativeQAAction.prepare ||
          action == NativeQAAction.start ||
          action == NativeQAAction.ticket) {
        if (!_authorized) {
          throw const FormatException(
            'Explicit native fixture authorization required',
          );
        }
        final available = await platform.available(binding);
        if (!current() || !available) {
          throw const FormatException('Native QA unavailable');
        }
      }
      if (!current()) throw const FormatException('Native QA scope changed');
      if (action == NativeQAAction.prepare) _possiblyPrepared = true;
      if (action == NativeQAAction.cancel) {
        _authorized = false;
        _ticket = null;
        _possiblyPrepared = false;
        await platform.cancel();
        if (!current()) throw const FormatException('Native QA scope changed');
      }
      final operation = api.nativeQA(
        action,
        binding,
        scopeCurrent: current,
        confirmed: explicit,
      );
      _pending = operation;
      final response = await operation;
      if (!current()) throw const FormatException('Native QA scope changed');
      if (action == NativeQAAction.ticket) _ticket = response.ticket;
      if (action == NativeQAAction.cancel) {
        _ticket = null;
        _possiblyPrepared = false;
      }
      return response;
    } catch (_) {
      if (gen == _generation && !_current) unawaited(invalidate());
      rethrow;
    } finally {
      _pending = null;
      _active = false;
    }
  }

  // Separate explicit native credential selection. No renderer receives
  // or supplies token/path/config; no host mutation or launch here.
  Future<bool> authorizeFixture({required bool explicit}) async {
    if (!explicit || !_current || _active) return false;
    _active = true;
    _authorized = false;
    final gen = _generation;
    try {
      final allowed = await platform.authorizeFixture(binding, explicit: true);
      if (gen != _generation || !_current) {
        if (gen == _generation) unawaited(invalidate());
        return false;
      }
      _authorized = allowed;
      return allowed;
    } finally {
      _active = false;
    }
  }

  Future<NativeQAResponse> status() =>
      _perform(NativeQAAction.status, explicit: false);
  Future<NativeQAResponse> prepare({required bool explicit}) =>
      _perform(NativeQAAction.prepare, explicit: explicit);
  Future<NativeQAResponse> start({required bool explicit}) =>
      _perform(NativeQAAction.start, explicit: explicit);
  Future<NativeQAResponse> ticket({required bool explicit}) =>
      _perform(NativeQAAction.ticket, explicit: explicit);
  Future<NativeQAResponse> cancel({required bool explicit}) =>
      _perform(NativeQAAction.cancel, explicit: explicit);
  // Separate explicit UI click: consuming a host ticket never opens an app.
  Future<String> launch({required bool explicit}) async {
    if (!_current || _active || !_authorized || !explicit || _ticket == null) {
      throw const FormatException('Native QA launch unavailable');
    }
    final t = _ticket!;
    _ticket = null;
    _active = true;
    final gen = _generation;
    try {
      final response = await platform.launch(t);
      _authorized = false;
      if (gen != _generation || !_current) {
        if (gen == _generation) unawaited(invalidate());
        return 'launchUnknown';
      }
      // Native launch status is NOT execution completion. A declined or
      // uncertain native attempt stops the exact pending host receiver.
      if (response != 'launchRequested') {
        // Seal cancellation attempt before any await; uncertain cancel
        // never authorizes another send during later lifecycle changes.
        _possiblyPrepared = false;
        try {
          await platform.cancel();
          final cancellation = api.nativeQA(
            NativeQAAction.cancel,
            binding,
            scopeCurrent: () => api.nativeQAHostScope == binding.host,
            confirmed: true,
          );
          _pending = cancellation;
          await cancellation;
          _possiblyPrepared = false;
        } catch (_) {}
      }
      return gen == _generation && _current ? response : 'launchUnknown';
    } finally {
      _pending = null;
      _active = false;
    }
  }

  // Invalidate synchronously, then best-effort cancel that same exact claim
  // only if its original verified host scope is still available. Never
  // retry a launch or claim. A changed active session may cancel its exact
  // prior request on the same verified host, never on a different host.
  Future<void> invalidate({bool closing = false}) {
    if (closing) _closed = true;
    return _invalidation ??= _invalidateOnce();
  }

  Future<void> _invalidateOnce() async {
    _generation++;
    _foreground = false;
    _ticket = null;
    _authorized = false;
    final pending = _pending;
    api.cancelNativeQARequests();
    await platform.cancel();
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    }
    if (_possiblyPrepared && api.nativeQAHostScope == binding.host) {
      _possiblyPrepared = false;
      try {
        await api.nativeQA(
          NativeQAAction.cancel,
          binding,
          scopeCurrent: () => api.nativeQAHostScope == binding.host,
          confirmed: true,
        );
      } catch (_) {
        /* Unknown; never retry. */
      }
    }
  }

  // Future owner must explicitly register/remove observer for its view.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(invalidate());
    // No automatic re-enable on resume; a fresh explicit flow is required.
  }
}
