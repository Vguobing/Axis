import 'outbox.dart';

/// Memory view of the durable metadata for one *verified* journal/actor.
/// The store never sees a chat body or bearer. Loaded records are not a queue:
/// they are questions to ask the authoritative journal, never jobs to execute.
final class OutboxSession {
  OutboxSession(this.store);
  final OutboxStore? store;
  OutboxScope? scope;
  bool ready = false;
  int _epoch = 0;
  int foreignCount = 0;
  final _entries = <String, OutboxEntry>{};
  final liveKeys = <String>{};
  final retryable = <String>{};
  List<OutboxEntry> get entries => List.unmodifiable(_entries.values);
  List<OutboxEntry> get restored => List.unmodifiable(
    _entries.values.where((entry) => !liveKeys.contains(entry.requestId)),
  );
  OutboxEntry? entry(String key) => _entries[key];

  void reset() {
    _epoch++;
    scope = null;
    ready = false;
    foreignCount = 0;
    _entries.clear();
    liveKeys.clear();
    retryable.clear();
  }

  Future<void> load(OutboxScope verifiedScope) async {
    // A different connection cannot carry even in-memory pending metadata.
    if (scope != verifiedScope) reset();
    scope = verifiedScope;
    final epoch = ++_epoch;
    ready = false;
    retryable.clear();
    final storage = store;
    if (storage == null) throw StateError('Private outbox unavailable');
    final all = await storage.list();
    final next = <String, OutboxEntry>{};
    var other = 0;
    final seen = <String>{};
    for (final entry in all) {
      if (!seen.add(entry.requestId)) {
        throw const FormatException('Duplicate outbox key');
      }
      if (entry.scope != verifiedScope) {
        other++;
        continue;
      }
      next[entry.requestId] = entry;
    }
    if (scope != verifiedScope || epoch != _epoch) {
      throw StateError('Recovery scope changed');
    }
    _entries
      ..clear()
      ..addAll(next);
    liveKeys.retainAll(next.keys);
    foreignCount = other;
    ready = true;
  }

  /// A prior same-key entry is reused byte-for-byte, including its original
  /// timestamp; new intent cannot replace another outstanding request.
  Future<OutboxEntry> prepare(OutboxEntry candidate, {bool live = true}) async {
    if (!ready || scope != candidate.scope || store == null) {
      throw StateError('Verified outbox not ready');
    }
    final previous = _entries[candidate.requestId];
    if (previous == null && _entries.isNotEmpty) {
      throw StateError('Another request needs recovery first');
    }
    if (previous != null && !previous.sameBinding(candidate)) {
      throw StateError('Request binding changed');
    }
    final entry = previous ?? candidate;
    final epoch = _epoch;
    try {
      await store!.put(entry); // awaited durable write before caller may send
    } catch (_) {
      ready = false;
      rethrow;
    }
    if (scope != entry.scope || epoch != _epoch) {
      throw StateError('Recovery scope changed');
    }
    _entries[entry.requestId] = entry;
    if (live) liveKeys.add(entry.requestId);
    retryable.remove(entry.requestId);
    return entry;
  }

  Future<void> confirm(OutboxEntry entry) async {
    final stored = _entries[entry.requestId];
    if (scope != entry.scope ||
        stored == null ||
        stored != entry ||
        store == null) {
      throw StateError('Confirmation binding changed');
    }
    final epoch = _epoch;
    try {
      await store!.remove(stored);
    } catch (_) {
      ready = false;
      liveKeys.remove(entry.requestId);
      rethrow;
    }
    if (scope != entry.scope || epoch != _epoch) {
      throw StateError('Recovery scope changed');
    }
    _entries.remove(entry.requestId);
    liveKeys.remove(entry.requestId);
    retryable.remove(entry.requestId);
  }
}
