import 'dart:convert';

import 'package:axis_client/real_local_preview.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const digest =
    '1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32';
const rid = 'fixture_request_1234';
Map<String, dynamic> output() => {
  'id': 'a',
  'role': 'assistant',
  'body': 'fixture reply',
  'sessionId': 's',
  'provenance': {
    'source': 'local_ollama',
    'engineId': 'ollama-local',
    'modelId': realLocalModelId,
    'modelDigest': digest,
    'outputDigest': sha256.convert(utf8.encode('fixture reply')).toString(),
    'requestId': rid,
    'generatedTokens': 2,
    'doneReason': 'stop',
  },
};

class _Fake implements RealPreviewClient {
  int calls = 0;
  String? requestId;
  bool closed = false, lose = false;
  RealPreviewSnapshot snapshot = const RealPreviewSnapshot(
    messages: [],
    ready: true,
  );
  PreviewReceipt result = PreviewReceipt.pending;
  @override
  Future<RealPreviewSnapshot> refresh() async => snapshot;
  @override
  Future<void> submit(String id, String body) async {
    calls++;
    requestId = id;
    if (lose) throw StateError('fixture lost response');
  }

  @override
  Future<PreviewReceipt> receipt(String id, String body) async => result;
  @override
  void close() {
    closed = true;
  }
}

void main() {
  test('actual provenance constraints reject forgery', () {
    expect(RealPreviewMessage.fromJson(output()).model, realLocalModelId);
    for (final field in [
      'modelDigest',
      'outputDigest',
      'source',
      'requestId',
      'doneReason',
      'generatedTokens',
    ]) {
      final row = output();
      row['provenance'][field] = 'bad';
      expect(() => RealPreviewMessage.fromJson(row), throwsFormatException);
    }
    final row = output();
    row['provenance']['extra'] = true;
    expect(() => RealPreviewMessage.fromJson(row), throwsFormatException);
  });
  testWidgets('single turn retains unknown without retry; read-back only', (
    tester,
  ) async {
    final fake = _Fake()
      ..lose = true
      ..result = PreviewReceipt.notRecorded;
    await tester.pumpWidget(RealLocalPreviewApp(client: fake));
    await tester.pump();
    await tester.enterText(
      find.byKey(const ValueKey('real-preview-composer')),
      'fixture prompt',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('real-preview-send')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(fake.calls, 1);
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('real-preview-composer')),
          )
          .readOnly,
      false,
    );
    expect(find.byType(SelectableText), findsNothing);
    expect(find.textContaining('结果待确认'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('real-preview-composer')),
      'replacement prompt',
    );
    await tester.pump();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('real-preview-composer')),
          )
          .controller!
          .text,
      'fixture prompt',
    );
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('real-preview-send')))
          .onPressed,
      isNull,
    );
    fake.result = PreviewReceipt.committed;
    fake.snapshot = RealPreviewSnapshot(
      messages: [
        const RealPreviewMessage('u', 'user', 'fixture prompt'),
        RealPreviewMessage(
          'a',
          'assistant',
          'fixture reply',
          requestId: fake.requestId,
          model: realLocalModelId,
        ),
      ],
      ready: false,
      completed: true,
    );
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('fixture reply'), findsOneWidget);
    expect(find.text('本次测试已完成'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('real-preview-composer')),
          )
          .readOnly,
      false,
    );
    expect(find.byType(SelectableText), findsNothing);
    expect(find.text('单次验证已完成，不会再次发送'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('real-preview-composer')),
      'retry prompt',
    );
    await tester.pump();
    expect(
      tester
          .widget<TextField>(
            find.byKey(const ValueKey('real-preview-composer')),
          )
          .controller!
          .text,
      isEmpty,
    );
    expect(fake.calls, 1);
    expect(
      tester
          .widget<IconButton>(find.byKey(const ValueKey('real-preview-send')))
          .onPressed,
      isNull,
    );
    await tester.pumpWidget(const SizedBox());
    expect(fake.closed, true);
  });
}
