// The transport/controller owns evidence classification. The workbench owns
// the lifetime of a submitted immutable intent, including previous uncertainty.
enum MutationDisposition { confirmed, rejected, unknown }

final class MutationOutcome<T> {
  const MutationOutcome.confirmed(T this.value)
    : disposition = MutationDisposition.confirmed;
  const MutationOutcome.rejected()
    : disposition = MutationDisposition.rejected,
      value = null;
  const MutationOutcome.unknown()
    : disposition = MutationDisposition.unknown,
      value = null;

  final MutationDisposition disposition;
  final T? value;

  bool get isConfirmed => disposition == MutationDisposition.confirmed;
}

// B should be an immutable value (e.g. a Dart record of strings). A retry
// reuses the full binding, not merely the idempotency key.
final class PendingMutation<B> {
  const PendingMutation(this.binding, {this.wasUncertain = false});
  final B binding;
  final bool wasUncertain;

  // Null means it is safe to release this intent's local lock. A 4xx on a
  // later attempt cannot erase uncertainty about an earlier possible commit.
  PendingMutation<B>? resolve<T>(MutationOutcome<T> outcome) {
    return switch (outcome.disposition) {
      MutationDisposition.confirmed => null,
      MutationDisposition.rejected when !wasUncertain => null,
      MutationDisposition.rejected => this,
      MutationDisposition.unknown =>
        wasUncertain ? this : PendingMutation(binding, wasUncertain: true),
    };
  }
}

// An unexpected controller exception cannot prove a mutation was rejected.
Future<MutationOutcome<T>> mutationAttempt<T>(
  Future<MutationOutcome<T>> Function() submit,
) async {
  try {
    return await submit();
  } catch (_) {
    return const MutationOutcome.unknown();
  }
}
