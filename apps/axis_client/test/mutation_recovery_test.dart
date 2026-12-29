import 'package:axis_client/mutation_recovery.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const binding = (
    session: 'original-session',
    body: 'message',
    key: 'original-key',
  );
  const pending = PendingMutation(binding);

  test('first definite rejection and confirmation release a local lock', () {
    expect(pending.resolve(const MutationOutcome<String>.rejected()), isNull);
    expect(
      pending.resolve(const MutationOutcome<String>.confirmed('id')),
      isNull,
    );
  });
  test('a later definite rejection never erases previous uncertainty', () {
    final unknown = pending.resolve(const MutationOutcome<String>.unknown())!;
    expect(unknown.wasUncertain, isTrue);
    expect(unknown.binding, binding);
    final rejected = unknown.resolve(const MutationOutcome<String>.rejected())!;
    expect(rejected, same(unknown));
    expect(rejected.binding, binding);
    final stillUnknown = rejected.resolve(
      const MutationOutcome<String>.unknown(),
    )!;
    expect(stillUnknown, same(unknown));
    expect(
      stillUnknown.resolve(const MutationOutcome<String>.confirmed('id')),
      isNull,
    );
  });
  test('controller error is conservatively unknown', () async {
    final result = await mutationAttempt<String>(
      () async => throw StateError('lost'),
    );
    expect(result.disposition, MutationDisposition.unknown);
  });
}
