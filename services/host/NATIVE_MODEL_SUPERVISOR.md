# Native QA launch supervision: integration boundary

This source is not imported by the current host, has no routes or UI,
and defaults to unsupported. Existing V1, managed host, databases,
helper package and installed application are not modified. No new app
launch, actual model execution, or external API occurred in this slice.

## Implemented real components

- `native_model_launch_manifest.mjs`: a trusted build/installation
  manifest fixes the dedicated private canonical QA root, bundle ID,
  sorted exact eight-file SHA256 allowlist and canonical manifest digest.
  Verify fixed directory/file identity, owner, permissions, no symlink,
  bounded hashes, no extra entries, strict/deep Apple codesign, precise
  Info.plist profile/protocol, and **exactly** sandbox + read-only
  user-selected file entitlement. Recheck inode/size/time identities after
  verification. No actual models, arbitrary files, process launch, or
  shell. The only subprocess calls are fixed absolute Apple codesign
  and plutil for signature/property validation. Current verifier accepts
  only a dedicated private disposable QA root; not an installed
  production application or general directory. Expected hashes must be
  reviewed at build/install, not learned from an arbitrary runtime path.
- `native_model_supervisor.mjs`: real independent positive baseline
  of TCP4/TCP6, UDP4/UDP6 and Unix dummy socket, only literal loopback
  and a private temporary socket. All five must reach exactly one hit.
  Additional traffic closes receiver and makes claim unknown. Real
  dedicated container receipt read/strict parser, atomic grants and
  heartbeat are used, rather than parsing CLI output or accepting
  caller-supplied counts. No network server reachable beyond loopback.
- An explicit exact request requires current host runtime, instance,
  journal, actor, project, session, request, approval, pinned light
  model ID/hash/bytes, fixed prompt digest and reviewed manifest digest.
  Trusted synchronous journal callbacks must authorize exact scope,
  durably commit the single claim before one launch ticket can escape,
  verify current claim throughout, and atomically persist terminal
  metadata or conservative unknown. They are an **in-process contract**,
  not credentials or production journal implementation. A rejected or
  unconfirmed claim poisons further starts on that supervisor. No claim
  retry or arbitrary command/prompt/model path.
- A launch ticket consists of fixed bundle identity/digest and the six
  known local probe args (four ephemeral ports, private Unix probe
  socket and fresh nonce), exact scope and expiry. One consumption by
  its trusted host handle. Reverify the entire bundle/path at ticket
  consumption. Ticket does not launch anything or prove launch.
  Receiver proceeds only after ticket consumed. The native UI still
  requires independent deliberate user action.
- On future valid actual receipts: exact probe→grant→selected→READY→
  explicit RUN→RUN_GRANT→bounded result/diagnostic. A live current scope
  and independent receiver counts are rechecked before each grant and
  final receipt (including 150 ms settle). Fixed 42/EOG is quality pass;
  bounded diagnostic is quality fail, even if technical generation is
  complete. No arbitrary text/publication. Close/cancel/revoke/deadline,
  any malformed/missing/ambiguous or contradictory observation stops
  heartbeat and releases private receiver state, makes result unknown
  rather than claiming the native process stopped. No automatic retry.
  Independent setup 30 s; initial 120 s, postgrant 300 s, run 135 s (actual helper 120 s) windows. Wall-clock rollback or monotonic expiry fails closed; no stale grant after an asynchronous settle.

This verifier prevents detectable accidental substitutions and requires
reviewed exact content. Ad-hoc QA signatures, same-user container files,
and separate launch are not a cryptographic guarantee against malicious
same-user modification or a complete launch-to-running-process identity
proof. Runtime observations are named `native_qa_receiver_observation_unpublished`,
not a trusted production provider response.

## Next narrow source integration, not yet implemented

1. Generate reviewed build manifest in packaging and pin it inside a
   verified outer signed desktop bundle alongside the fixed signed native
   helper with minimal sandbox/read-only entitlement. Replace temporary
   QA-root policy with a specific signed package location; preserve
   canonical path and content checks. Production needs proper signature
   identity and notarization/provenance. Desktop repeats outer/inner
   SecStaticCode validation and exact manifest immediately before launch.
2. Add a default-off disposable managed host option around this component
   (do not change the existing default host or any live SQLite).
   Exact local admin HMAC envelope binds runtimeId/instanceId/port/
   journalId/nonce/time/action/params, approval ID, request ID, scope,
   fixed prompt/model/manifest digests. Distinct request/approval
   decisions and one-use nonce; no remote phone launch, bearer-only
   authorization, real user project or arbitrary payload. Managed
   health capability must be false/absent until all installed dependencies
   and trusted authority are actually verified. Status/recover read-only.
   A new production migration/ledger implementation must implement this
   claim/current/settle/abort interface transactionally and be reviewed;
   current 7B-only ledger must not represent the fixed 0.5B as 7B.
3. Use existing desktop native boundary in MainFlutterWindow (not
   implemented here): add separate method channel for QA launch.
   Verified local host returns a one-use ticket over bound authenticated
   current scope. The Swift handler independently validates manifest,
   fixed path and ticket shape; native explicit confirmation then
   NSWorkspace.openApplication(at: fixedHelperURL, configuration: ...)
   with exact six arguments only, allowsRunningApplicationSubstitution
   false and createsNewApplicationInstance true. Never route through
   shell/CLI, never accept app URL/arbitrary argument list from HTTP.
   App's successful open callback is merely launch requested; helper
   must enter independently verified runtime and explicit Step 1 probe.
4. Keep actual helper's explicit read-only PowerBox selection and
   Step 3 one-shot run. Scoped user authorization required again for
   any actual test. User is never forced to set up VPN or grant broad
   file access. TCC denial for exact own-container receipt means stop,
   no bypass or alternate path. No native UI launch in this source task.
5. Actual end-to-end test in disposable managed runtime: one human launch,
   live receiver grant, correct pinned lightweight artifact, current
   explicit run, atomic separately typed host receipt and quality
   determination. Exercise cancellation/revocation/close/restart while
   preserving unknown. A real workspace answer requires separate output
   consent/publication and exact provenance; fixed QA diagnostic cannot
   be presented as a user conversation. Actual helper twice generated,
   second EOG/UTF-8 with contains42; strict quality still failed.

## Verified

The separate previously built actual signed QA artifact was re-read by
the manifest verifier (exact previous executable SHA matched, strict/deep
signature and two entitlements, all eight artifact hashes checked). No
launch, model access or user container modification.

`node --test tests/native_model_supervisor.test.mjs tests/native_inference_receipt_fixture.test.mjs tests/native-offline-container-receipt.test.mjs`
19/19 passed. New 7 supervisor tests build/sign **synthetic stub code
only** (never execute it), verify exact content and tampering failure;
supervisor independently runs all five genuine temporary local positive
baselines, proves disposable SQLite claim committed before one ticket,
denies wrong authority/model, refuses unconfirmed claim without ticket,
cancels and fences replay, detects actual extra TCP connection, and
observes current-scope revocation, setup-close and process-local clock rollback. No actual helper receipt or new
terminal generation is imported by the supervisor tests; the existing
container protocol and receipt ledger fixture tests cover synthetic
receipt terminal metadata and transaction semantics separately.


### Native ticket ABI review correction

Independent review found the initial supervisor Unix socket name was not
accepted by the unchanged native helper guard. The supervised path now
uses exactly `/private/tmp/axis-offline-probe.XXXXXX/proxy.sock` (unique
six-character mkdtemp suffix) like the previously proven receiver.
`tests/native-model-ticket-abi-test.c` compiles the **actual unchanged**
native guard functions with the original probe entrypoint renamed and
never invoked. The Node test passes its actual generated six args into
that pure validator and checks the earlier wrong path is rejected.
No changes to the helper's allowed path or socket destination, and no
app/model execution.

The receipt poll now captures the first exact nonce-directory's
device/inode/birthtime, requires identity at each read/write and after
the final settle, and only cleans up if that identity still matches.
This detects ordinary directory replacement, not hostile same-user
TOCTOU. Wall-clock rollback and monotonic phase deadlines are checked
before writes/ticket/terminal and again after asynchronous settle.
The initial setup itself is bounded and close during pending baseline
does not commit a claim or issue a ticket. Actual receipt-directory
replacement was not simulated against the user's home container;
existing private temporary container tests remain separate.
