import 'dart:convert';

import 'axis_api.dart';

/// Selected desktop conversation export only. Scope identifiers are used for
/// verification, never written to the export document.
typedef ConversationExportScope = ({
  String runtimeId,
  String journalId,
  String actorId,
  String projectId,
  String sessionId,
});

typedef ExportHistoryReader = Future<AxisHistoryPage> Function(
  String sessionId,
  int beforeSeq,
  int limit,
);

enum ConversationExportError {
  invalidSnapshot,
  tooLarge,
  scopeChanged,
  incomplete,
  readFailed,
}

/// Fixed redacted failure, never wraps a platform or server error string.
final class ConversationExportException implements Exception {
  const ConversationExportException(this.code);
  final ConversationExportError code;
  @override
  String toString() => 'Conversation export: ${code.name}';
}

Never _fail(ConversationExportError code) =>
    throw ConversationExportException(code);

bool _hexId(String value) =>
    value.length == 64 && RegExp(r'^[0-9a-f]{64}$').hasMatch(value);

/// A fully assembled document. Preparing it never writes any file. A caller
/// must obtain an explicit native save-panel choice and recheck its scope.
final class ConversationExportDocument {
  const ConversationExportDocument._({
    required this.jsonText,
    required this.suggestedBasename,
    required this.messageCount,
  });

  final String jsonText;
  final String suggestedBasename;
  final int messageCount;
}

/// Captures the host snapshot exactly once at the user's export action. The
/// current host journal appends immutable messages with increasing global seq;
/// gaps between messages are expected when other conversations append.
final class ConversationExportSnapshot {
  ConversationExportSnapshot._(
    this.scope,
    this._title,
    this._count,
    this._tail,
    this._capturedAt,
  );

  static const maxMessages = 500;
  static const maxDocumentBytes = 8 * 1024 * 1024;
  static const _snapshotLimit = 100;
  static const _pageLimit = 50;

  final ConversationExportScope scope;
  final String _title;
  final int _count;
  final List<Json> _tail;
  final DateTime _capturedAt;

  /// The UI must only supply a fresh, authenticated, verified local host
  /// snapshot and capability-gated reader. Never substitute the visible UI
  /// history cache, remote/mobile scope, or unverified fallback host.
  factory ConversationExportSnapshot.capture({
    required ConversationExportScope scope,
    required Json workbench,
    required DateTime capturedAt,
  }) {
    if (!_hexId(scope.runtimeId) ||
        !_hexId(scope.journalId) ||
        scope.actorId != 'host-admin' ||
        !AxisHistoryPage.validId(scope.projectId) ||
        !AxisHistoryPage.validId(scope.sessionId) ||
        workbench['selectedSessionId'] != scope.sessionId) {
      _fail(ConversationExportError.invalidSnapshot);
    }

    final sessions = workbench['sessions'];
    final projects = workbench['projects'];
    if (sessions is! List ||
        projects is! List ||
        sessions.length > 100 ||
        projects.length > 100) {
      _fail(ConversationExportError.invalidSnapshot);
    }
    final sessionRows = sessions
        .where((row) => row is Json && row['id'] == scope.sessionId)
        .toList();
    final projectRows = projects
        .where((row) => row is Json && row['id'] == scope.projectId)
        .toList();
    if (sessionRows.length != 1 || projectRows.length != 1) {
      _fail(ConversationExportError.invalidSnapshot);
    }
    final session = sessionRows.single as Json;
    final count = session['messageCount'];
    final title = session['title'];
    if (session['projectId'] != scope.projectId ||
        count is! int ||
        count < 0 ||
        title is! String ||
        title.trim().isEmpty ||
        title.length > 100) {
      _fail(ConversationExportError.invalidSnapshot);
    }
    if (count > maxMessages) _fail(ConversationExportError.tooLarge);
    final List<Json> tail;
    try {
      tail = AxisHistoryPage.validateMessages(
        workbench['messages'],
        scope.sessionId,
        _snapshotLimit,
      );
    } on FormatException {
      _fail(ConversationExportError.invalidSnapshot);
    }
    if (tail.length != (count < _snapshotLimit ? count : _snapshotLimit)) {
      _fail(ConversationExportError.incomplete);
    }
    // A safe filename is generated solely from a bounded UTC date, not the
    // conversation title, user data, path, scope identifiers, or raw URL.
    final date = capturedAt.toUtc();
    if (date.year < 1 || date.year > 9999) {
      _fail(ConversationExportError.invalidSnapshot);
    }
    return ConversationExportSnapshot._(scope, title, count, tail, date);
  }

  /// This call makes only explicitly requested older history reads. It never
  /// returns a partial document, retries, expands its scope, or writes files.
  /// `isCurrent` must check the same API object, verified runtime/journal,
  /// actor, selected project/session, generation, freshness and capability.
  /// New append-only messages after capture are intentionally excluded.
  Future<ConversationExportDocument> prepare({
    required ExportHistoryReader readHistory,
    required bool Function(ConversationExportScope scope) isCurrent,
  }) async {
    void checkScope() {
      // A broken caller-supplied predicate is not evidence of current scope.
      try {
        if (isCurrent(scope)) return;
      } catch (_) {
        // Fail with the fixed redacted error below.
      }
      _fail(ConversationExportError.scopeChanged);
    }

    Future<AxisHistoryPage> pageBefore(int before, int limit) async {
      checkScope();
      AxisHistoryPage result;
      try {
        result = await readHistory(scope.sessionId, before, limit);
      } catch (_) {
        checkScope();
        _fail(ConversationExportError.readFailed);
      }
      checkScope();
      if (result.sessionId != scope.sessionId) {
        _fail(ConversationExportError.incomplete);
      }
      // Re-validate against this exact request: a callback may accidentally
      // hand back a valid page created for a different cursor or limit.
      try {
        return AxisHistoryPage.parse(
          {
            'sessionId': result.sessionId,
            'messages': result.messages,
            'hasMore': result.hasMore,
            'nextBeforeSeq': result.nextBeforeSeq,
          },
          scope.sessionId,
          before,
          limit,
        );
      } on FormatException {
        _fail(ConversationExportError.incomplete);
      }
    }

    checkScope();
    var messages = [..._tail];
    final ids = <String>{for (final row in messages) row['id'] as String};
    // For a short nonempty snapshot, verify there truly is no older page.
    // Empty snapshots have no message anchor; the authoritative count of zero
    // is sufficient. No cursor is guessed, including at max safe sequence.
    if (_count == messages.length && messages.isNotEmpty) {
      final page = await pageBefore(messages.first['seq'] as int, 1);
      if (page.messages.isNotEmpty || page.hasMore) {
        _fail(ConversationExportError.incomplete);
      }
    }
    while (messages.length < _count) {
      final remaining = _count - messages.length;
      final limit = remaining < _pageLimit ? remaining : _pageLimit;
      final page = await pageBefore(messages.first['seq'] as int, limit);
      if (page.messages.length != limit ||
          page.hasMore != (remaining > limit)) {
        _fail(ConversationExportError.incomplete);
      }
      for (final row in page.messages) {
        if (!ids.add(row['id'] as String)) {
          _fail(ConversationExportError.incomplete);
        }
      }
      messages = [...page.messages, ...messages];
    }

    checkScope();
    if (messages.length != _count) _fail(ConversationExportError.incomplete);
    // Export only user-facing title and message text/role/time. Internal IDs,
    // host address, tokens, model credentials, device data, approval payloads
    // and action references are absent. The exact transcript itself may of
    // course contain secrets manually typed into messages; the UI must warn
    // before asking where to save it. This is a transcript, not a journal backup.
    final json = const JsonEncoder.withIndent('  ').convert({
      'format': 'axis-conversation',
      'version': 1,
      'title': _title,
      'capturedAt': _capturedAt.toIso8601String(),
      'messageCount': messages.length,
      'messages': [
        for (final row in messages)
          {
            'role': row['role'],
            'body': row['body'],
            'createdAtMillis': row['createdAt'],
          },
      ],
    });
    if (utf8.encode('$json\n').length > maxDocumentBytes) {
      _fail(ConversationExportError.tooLarge);
    }
    String two(int i) => i.toString().padLeft(2, '0');
    final stamp =
        '${_capturedAt.year.toString().padLeft(4, '0')}'
        '${two(_capturedAt.month)}${two(_capturedAt.day)}-'
        '${two(_capturedAt.hour)}${two(_capturedAt.minute)}'
        '${two(_capturedAt.second)}Z';
    checkScope();
    return ConversationExportDocument._(
      jsonText: '$json\n',
      suggestedBasename: 'axis-conversation-$stamp.json',
      messageCount: messages.length,
    );
  }
}
