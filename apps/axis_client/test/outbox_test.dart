import 'dart:convert';

import 'package:axis_client/outbox.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

OutboxScope scope({String journal = 'b'}) =>
    OutboxScope(runtimeId: 'a' * 64, journalId: journal * 64);

OutboxEntry entry({
  OutboxKind kind = OutboxKind.message,
  OutboxScope? host,
  int createdAt = 1234,
  String? requestId,
  String? digest,
  String? target,
  int? revision,
  String? choice,
}) => OutboxEntry(
  scope: host ?? scope(),
  kind: kind,
  target: target ?? (kind == OutboxKind.project ? '' : 'original-Target-1'),
  digest: digest ?? outboxPayloadDigest('原始消息'),
  requestId: requestId ?? 'c' * 48,
  createdAt: createdAt,
  revision: revision,
  choice: choice,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('strict scope equality and exact entry fields; timestamp is not logical binding', () {
    final original = entry();
    final reloaded = OutboxEntry.decode(original.encode());
    expect(reloaded, original);
    expect(reloaded.scope, scope());
    expect(reloaded.scope.hashCode, scope().hashCode);
    expect(original.encode(), jsonEncode(original.toJson()));
    final reordered = Map.fromEntries(
      original.toJson().entries.toList().reversed,
    );
    expect(
      OutboxEntry.decode(const JsonEncoder.withIndent('  ').convert(reordered)),
      original,
    );
    final later = entry(createdAt: original.createdAt + 1);
    expect(later.sameBinding(original), isTrue);
    expect(later, isNot(original));
    expect(entry(host: scope(journal: 'd')).sameBinding(original), isFalse);
    expect(entry(target: 'different-session').sameBinding(original), isFalse);
    expect(entry(digest: 'f' * 64).sameBinding(original), isFalse);
    expect(original.matchesPayload('原始消息'), isTrue);
    expect(original.matchesPayload('不同消息'), isFalse);
    expect(original.encode(), isNot(contains('原始消息')));
    expect(original.toJson().keys.toSet(), {
      'version',
      'runtimeId',
      'journalId',
      'actorId',
      'kind',
      'target',
      'digest',
      'requestId',
      'createdAt',
    });
  });

  test(
    'Node JSON.stringify SHA-256 parity for fixed marker and Unicode input',
    () {
      expect(
        outboxPayloadDigest('demo_marker'),
        '0848b6b288ec88c4648017215f27bc868847072d5ae17b4d2df035c6c1c4e312',
      );
      expect(
        outboxPayloadDigest('你好\nLine\t雪'),
        'ec46498df68c95ecbc0b0ba80356bdd3991e741bfd1920cdd4f9547f3590759d',
      );
      expect(
        outboxPayloadDigest('普通 "消息" 😀'),
        'beef37ba960bc8e994700be27274b27e09c19e2ddec0995bbf93a6d8a86f073f',
      );
      expect(
        outboxPayloadDigest('a\u2028b\u2029c'),
        '18c6bee2c10cadf5dec772e4b216f9060a21814a302ce989e183178afcf43e1a',
      );
    },
  );

  test(
    'decision uses action digest and exact choice/revision, not a payload hash',
    () {
      final d = entry(
        kind: OutboxKind.decision,
        digest: 'd' * 64,
        revision: 2,
        choice: 'reject',
      );
      expect(OutboxEntry.decode(d.encode()), d);
      expect(d.toJson()['revision'], 2);
      expect(d.toJson()['choice'], 'reject');
      expect(d.matchesPayload('reject'), isFalse);
      expect(
        d.sameBinding(
          entry(
            kind: OutboxKind.decision,
            digest: 'd' * 64,
            revision: 2,
            choice: 'approve',
          ),
        ),
        isFalse,
      );
      expect(
        d.sameBinding(
          entry(
            kind: OutboxKind.decision,
            digest: 'd' * 64,
            revision: 1,
            choice: 'reject',
          ),
        ),
        isFalse,
      );
    },
  );

  test('reject malformed schemas, unknown fields, duplicate keys, unsafe scope and values', () {
    final m = entry().toJson();
    final invalid = <Map<String, dynamic>>[
      {...m, 'plaintext': 'synthetic sensitive text'},
      {...m, 'token': 'synthetic credential'},
      {...m, 'revision': 1},
      {...m, 'choice': null},
      {...m, 'version': true},
      {...m, 'version': 1.0},
      {...m, 'kind': 'unknown'},
      {...m, 'runtimeId': 'A' * 64},
      {...m, 'runtimeId': '${'a' * 64}\n'},
      {...m, 'journalId': 'b' * 63},
      {...m, 'actorId': 'other-user'},
      {...m, 'digest': 'F' * 64},
      {...m, 'requestId': 'c' * 47},
      {...m, 'target': 'abc/def'},
      {...m, 'target': 'abc\n'},
      {...m, 'createdAt': 0},
      {...m, 'createdAt': 1.5},
      {...m, 'createdAt': 9007199254740992},
      {...m, 'kind': 'project', 'target': 'non-empty'},
      {...m, 'kind': 'decision', 'choice': 'reject'},
      {...m, 'kind': 'decision', 'choice': 'reject', 'revision': 0},
      {...m, 'kind': 'decision', 'revision': 1, 'choice': 'unsupported'},
      Map<String, dynamic>.from(m)..remove('target'),
    ];
    for (final v in invalid) {
      expect(() => OutboxEntry.fromJson(v), throwsFormatException);
      expect(() => OutboxEntry.decode(jsonEncode(v)), throwsFormatException);
    }
    final original = entry().encode();
    expect(
      () => OutboxEntry.decode('{"version":1,${original.substring(1)}'),
      throwsFormatException,
    );
    expect(() => OutboxEntry.decode('[]'), throwsFormatException);
    expect(() => OutboxEntry.decode('{}'), throwsFormatException);
    expect(() => OutboxEntry.decode(' ' * 4097), throwsFormatException);
    expect(
      () => entry(kind: OutboxKind.project, target: 'session'),
      throwsFormatException,
    );
    expect(() => entry(kind: OutboxKind.decision), throwsFormatException);
  });

  test('native store confirms exact put/remove and rejects invalid or duplicate list atomically', () async {
    const channel = MethodChannel('axis/outbox-test');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final original = entry();
    Object? listReply = [original.encode()];
    Object? changeReply = true;
    final changes = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'list') return listReply;
      changes.add(call);
      return changeReply;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const store = NativeOutboxStore(channel);
    expect(await store.list(), [original]);
    await store.put(original);
    await store.remove(original);
    expect(changes.map((x) => x.method), ['put', 'remove']);
    expect(
      changes.every(
        (x) =>
            x.arguments is Map &&
            x.arguments.length == 1 &&
            OutboxEntry.decode(x.arguments['entry'] as String) == original,
      ),
      isTrue,
    );
    for (final malformed in [
      null,
      [false],
      [original.encode(), '{}'],
      [original.encode(), entry(host: scope(journal: 'd')).encode()],
      [original.encode(), original.encode()],
      List.filled(129, original.encode()),
    ]) {
      listReply = malformed;
      await expectLater(store.list(), throwsFormatException);
    }
    changeReply = false;
    await expectLater(store.put(original), throwsFormatException);
    changeReply = null;
    await expectLater(store.remove(original), throwsFormatException);
  });
}
