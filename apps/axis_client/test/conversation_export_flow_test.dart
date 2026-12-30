import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:axis_client/conversation_export.dart';
import 'package:axis_client/conversation_export_flow.dart';

const handle = '01234567-89ab-4cde-8fab-0123456789ab';

Future<ConversationExportDocument> document() =>
    ConversationExportSnapshot.capture(
      scope: (
        runtimeId: 'a' * 64,
        journalId: 'b' * 64,
        actorId: 'host-admin',
        projectId: 'demo-project',
        sessionId: 'demo-session',
      ),
      workbench: {
        'selectedSessionId': 'demo-session',
        'projects': [
          {'id': 'demo-project'},
        ],
        'sessions': [
          {
            'id': 'demo-session',
            'projectId': 'demo-project',
            'title': '合成对话',
            'messageCount': 0,
          },
        ],
        'messages': [],
      },
      capturedAt: DateTime.utc(2026, 12, 30),
    ).prepare(
      readHistory: (_, _, _) async => throw StateError('No page expected'),
      isCurrent: (_) => true,
    );

class FakeSave implements ConversationSavePlatform {
  Future<String?>? nextSelection;
  bool commitValue = true;
  bool commitThrows = false;
  final List<String> calls = [];
  String? digest;
  int? count;
  List<int>? copied;
  @override
  Future<String?> select({
    required String basename,
    required String digest,
    required int bytes,
    required bool english,
  }) async {
    calls.add('select');
    this.digest = digest;
    count = bytes;
    expect(basename, 'axis-conversation-20261230-000000Z.json');
    return nextSelection == null ? handle : await nextSelection;
  }

  @override
  Future<bool> commit(String id, Uint8List bytes) async {
    expect(id, handle);
    calls.add('commit');
    copied = List.of(bytes);
    if (commitThrows) throw StateError('hypothetical private native error');
    return commitValue;
  }

  @override
  Future<void> cancel(String id) async {
    expect(id, handle);
    calls.add('cancel');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'native availability accepts only exact true boolean map without arguments',
    () async {
      const channel = MethodChannel('axis/conversation-export-save');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final candidate = const NativeConversationSavePlatform();
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      for (final response in <Object?>[
        {'available': true},
        {'available': false},
        null,
        true,
        {'available': 1},
        {'available': 'true'},
        {'available': true, 'extra': true},
        {'other': true},
      ]) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'availability');
          expect(call.arguments, isNull);
          return response;
        });
        expect(
          await candidate.availability(),
          response is Map &&
              response.length == 1 &&
              identical(response['available'], true),
        );
      }
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'unavailable'),
      );
      expect(await candidate.availability(), isFalse);
      messenger.setMockMethodCallHandler(channel, null);
      expect(await candidate.availability(), isFalse);
    },
  );

  test('selection gets digest and length only, then fresh scope proof and exact content once', () async {
    final d = await document(), p = FakeSave();
    var reproofs = 0;
    final result = await saveConversationDocument(
      document: d,
      platform: p,
      english: false,
      isCurrent: () => true,
      verifyCurrent: () async {
        reproofs++;
        expect(p.calls, ['select']);
        return true;
      },
    );
    expect(result, ConversationSaveOutcome.saved);
    expect(reproofs, 1);
    expect(p.calls, ['select', 'commit', 'cancel']);
    expect(p.count, utf8.encode(d.jsonText).length);
    expect(p.digest, sha256.convert(utf8.encode(d.jsonText)).toString());
    expect(utf8.decode(p.copied!), d.jsonText);
  });
  test('stale before dialog and after selection or during reproof never dispatches commit', () async {
    final d = await document();
    for (final change in ['before', 'after', 'during']) {
      var current = change != 'before';
      final p = FakeSave();
      final selection = Completer<String?>();
      if (change == 'after') p.nextSelection = selection.future;
      final pending = saveConversationDocument(
        document: d,
        platform: p,
        english: true,
        isCurrent: () => current,
        verifyCurrent: () async {
          if (change == 'during') current = false;
          return true;
        },
      );
      if (change == 'after') {
        current = false;
        selection.complete(handle);
      }
      expect(await pending, ConversationSaveOutcome.changed);
      expect(p.calls, change == 'before' ? [] : ['select', 'cancel']);
    }
  });
  test(
    'cancel, rejected reproof, malformed handle or commit failure never retry',
    () async {
      final d = await document();
      final no = FakeSave()..nextSelection = Future.value(null);
      Future<ConversationSaveOutcome> go(FakeSave p, {bool reproof = true}) =>
          saveConversationDocument(
            document: d,
            platform: p,
            english: false,
            isCurrent: () => true,
            verifyCurrent: () async => reproof,
          );
      expect(await go(no), ConversationSaveOutcome.cancelled);
      expect(no.calls, ['select']);
      final invalid = FakeSave()..nextSelection = Future.value('not-a-handle');
      expect(await go(invalid), ConversationSaveOutcome.failed);
      expect(invalid.calls, ['select']);
      final stale = FakeSave();
      expect(await go(stale, reproof: false), ConversationSaveOutcome.changed);
      expect(stale.calls, ['select', 'cancel']);
      for (final p in [
        FakeSave()..commitValue = false,
        FakeSave()..commitThrows = true,
      ]) {
        expect(await go(p), ConversationSaveOutcome.unknown);
        expect(p.calls, ['select', 'commit', 'cancel']);
      }
    },
  );
}
