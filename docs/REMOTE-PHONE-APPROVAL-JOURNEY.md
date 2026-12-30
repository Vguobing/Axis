# Mobile approvals and results: evidence-first journey

## Product behavior

The phone approvals pane is scoped to the selected conversation. It groups the existing verified snapshot into local original requests awaiting confirmation, pending decisions, and compact history. Ordering within each group stays as the host provided it; no DB, snapshot, outbox record or opaque identifier is rewritten. The existing All/Pending filter and pending badge remain. History is not another opportunity to execute a decision.

The only supported action is the existing local SQLite marker (`demo_marker` on the wire): approve stores one marker, reject stores none. This is neither a shell command nor a file modification, AI inference, provider bill or external service. History states completion only for a fresh, matching marker record with the expected effect count (one for succeeded, zero for rejected). Stale, malformed, contradictory or unresolved records remain explicitly unconfirmed, even if a previous host snapshot claimed a terminal status. Read-only evidence shows original host title, description, operation kind, target ID, session ID, revision, full digest, observed count and available timestamps. The UI does not reconstrue a supplied description as an executable instruction.

Each pending decision requires a dedicated approve/reject confirmation displaying the exact operation effect and full authorization binding before the explicit action. Opening evidence or canceling does not submit requests. Existing receipt, auth, scope, freshness, modal lifecycle and metadata-only outbox gates are retained. For a new decision or a retry of the original exact request, the phone additionally requires a matching canonical target/session, positive safe integral revision, exact lowercase 64-hex digest, supported pending marker, and integer effectCount exactly zero. Missing/contradictory count disables both decisions. Full original title and description must each be valid UTF-16 and no longer than 8192 code units; otherwise review cannot be complete and decisions are disabled with an explanation. Summaries may abbreviate. Untrusted control/bidi characters are made visible as literal escaped Unicode, valid Chinese and emoji are preserved, and all text is passive (no HTML/link/command handling). The original records are unchanged.

An unresolved local original stays prioritized even if a later host record appears terminal. The existing recovery route remains accessible; lookup precedes explicit retry and the exact request key, digest, revision, target and choice are retained. No automatic replay, inferred approval or reverse decision. The same stricter review gate applies to exact original decision retry.

## Scope and validation

Source only: `apps/axis_client/lib/remote_axis_home.dart`, `apps/axis_client/lib/remote_approval_presentation.dart`, `apps/axis_client/test/remote_axis_home_test.dart`, `apps/axis_client/test/remote_approval_presentation_test.dart`. No desktop workbench UI, transport/native/backend protocol or production credentials changed. Actual installed macOS client and physical iPhone were not launched or modified; this is synthetic Flutter validation, not native device/accessibility QA.

From `apps/axis_client`:

```sh
flutter analyze --no-pub lib/remote_approval_presentation.dart lib/remote_axis_home.dart test/remote_approval_presentation_test.dart test/remote_axis_home_test.dart
AXIS_PHONE_APPROVAL_QA_DIR=/tmp/axis-phone-approval-visual flutter test --no-pub test/remote_approval_presentation_test.dart test/remote_axis_home_test.dart
flutter test --no-pub test/remote_*test.dart test/native_remote_wire_test.dart test/workspace_settings_relocation_test.dart test/preferences_and_sync_test.dart test/workbench_test.dart test/mutation_transport_ui_test.dart test/outbox_integration_test.dart
```

The visual fixture captures normal and adversarial synthetic records in 390×844 Chinese dark and 320×680 English light views, including the list, complete scrollable confirmation/evidence and history. It exercises actual widgets, with synthetic credentials, local fake host wire and in-memory outbox; it never calls a real host/phone. The fixtures verify explicit decisions, exact preserved digest/choice, declined actions, exact original recovery after lost POST, no false terminal state after cleanup failure/stale status, no overflow on the narrow layout, and long/control-containing text kept passive. Screenshots are transient developer artifacts, not project assets.
