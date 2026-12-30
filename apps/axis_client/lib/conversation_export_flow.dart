// Two-phase export: only an explicit user action calls select. A stale
// workbench or failed fresh journal verification cannot commit a save handle.
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'conversation_export.dart';

enum ConversationSaveOutcome { saved, cancelled, changed, failed, unknown }

abstract interface class ConversationSavePlatform {
  Future<String?> select({
    required String basename,
    required String digest,
    required int bytes,
    required bool english,
  });
  Future<bool> commit(String handle, Uint8List bytes);
  Future<void> cancel(String handle);
}

/// Deliberately separate from credentials and local host channels. No path,
/// bearer or scope metadata is sent to the native file-writing channel.
final class NativeConversationSavePlatform implements ConversationSavePlatform {
  const NativeConversationSavePlatform();
  static const _channel = MethodChannel('axis/conversation-export-save');

  /// Signed native policy and entitlement check only; no panel or path.
  Future<bool> availability() async {
    try {
      final value = await _channel
          .invokeMethod<Object?>('availability')
          .timeout(const Duration(seconds: 3));
      return value is Map &&
          value.length == 1 &&
          value['available'] is bool &&
          value['available'] == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> select({
    required String basename,
    required String digest,
    required int bytes,
    required bool english,
  }) async {
    final value = await _channel.invokeMethod<Object?>('select', {
      'basename': basename,
      'digest': digest,
      'count': bytes,
      'english': english,
    });
    if (value == null) return null;
    if (value is Map &&
        value.length == 1 &&
        value['handle'] is String &&
        _handle(value['handle'] as String)) {
      return value['handle'] as String;
    }
    throw const FormatException('Invalid save handle');
  }

  @override
  Future<bool> commit(String handle, Uint8List bytes) async {
    final value = await _channel.invokeMethod<Object?>('commit', {
      'handle': handle,
      'bytes': bytes,
    });
    return value is Map && value.length == 1 && value['saved'] == true;
  }

  @override
  Future<void> cancel(String handle) async {
    await _channel.invokeMethod<void>('cancel', {'handle': handle});
  }

  Future<void> cancelAll() async {
    await _channel.invokeMethod<void>('cancelAll');
  }
}

bool _handle(String value) =>
    RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$')
        .stringMatch(value) ==
    value;

/// The document has already been verified by ConversationExportSnapshot.
/// At user selection, native receives only the safe basename/hash/length;
/// content remains in memory until the exact current scope is reverified.
/// Any result after commit dispatch other than affirmative true is unknown:
/// never infer that a file is absent or retry a potentially completed write.
Future<ConversationSaveOutcome> saveConversationDocument({
  required ConversationExportDocument document,
  required ConversationSavePlatform platform,
  required bool english,
  required bool Function() isCurrent,
  required Future<bool> Function() verifyCurrent,
}) async {
  bool current() {
    try {
      return isCurrent();
    } catch (_) {
      return false;
    }
  }

  if (!current()) return ConversationSaveOutcome.changed;
  final bytes = Uint8List.fromList(utf8.encode(document.jsonText));
  if (bytes.isEmpty ||
      bytes.length > ConversationExportSnapshot.maxDocumentBytes) {
    return ConversationSaveOutcome.failed;
  }
  String? selected;
  var dispatched = false;
  try {
    selected = await platform.select(
      basename: document.suggestedBasename,
      digest: sha256.convert(bytes).toString(),
      bytes: bytes.length,
      english: english,
    );
    if (selected == null) return ConversationSaveOutcome.cancelled;
    if (!_handle(selected)) return ConversationSaveOutcome.failed;
    if (!current() || !await verifyCurrent() || !current()) {
      return ConversationSaveOutcome.changed;
    }
    dispatched = true;
    final saved = await platform.commit(selected, bytes);
    return saved
        ? ConversationSaveOutcome.saved
        : ConversationSaveOutcome.unknown;
  } catch (_) {
    // Never propagate native file paths or untrusted host error text.
    return dispatched
        ? ConversationSaveOutcome.unknown
        : ConversationSaveOutcome.failed;
  } finally {
    if (selected != null && _handle(selected)) {
      try {
        await platform.cancel(selected);
      } catch (_) {}
    }
    // Best effort to clear this temporary byte buffer. Immutable Dart strings
    // are GC-managed, not secure-memory storage.
    bytes.fillRange(0, bytes.length, 0);
  }
}
