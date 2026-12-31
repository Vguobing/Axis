import 'local_workbench_candidate.dart';

/// Read-only presentation of the *currently verified* private candidate.
/// This does not grant a route, authorization, model selection or runtime
/// startup capability. The host snapshot remains the sole authority.
enum CandidateModelSettingsState {
  none,
  connectionUnconfirmed,
  ready,
  pending,
  recoveryUnconfirmed,
  unknown,
  completed,
  exhausted,
}

CandidateModelSettingsState candidateModelSettingsState({
  required bool connected,
  required bool verified,
  required CandidateWorkbenchState? state,
  required bool recoveryUnconfirmed,
}) {
  if (!connected) return CandidateModelSettingsState.none;
  if (!verified || state == null) {
    return CandidateModelSettingsState.connectionUnconfirmed;
  }
  return switch (state.state) {
    'pending' => CandidateModelSettingsState.pending,
    'unknown' => CandidateModelSettingsState.unknown,
    _ when recoveryUnconfirmed =>
      CandidateModelSettingsState.recoveryUnconfirmed,
    'ready' => CandidateModelSettingsState.ready,
    'completed' => CandidateModelSettingsState.completed,
    'exhausted' => CandidateModelSettingsState.exhausted,
    _ => CandidateModelSettingsState.connectionUnconfirmed,
  };
}
