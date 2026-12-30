# Dedicated signed availability-only QA staging (source only)

The user has declined another actual model test. This slice therefore
prepares a reproducible **read-only availability** harness, not another
model run or production release. No staged client build, app launch,
native picker, model, user's real host or credential was accessed by
this implementation.

## Why the distinct mode is necessary

The ordinary Flutter entrypoint defaults to port 8788 and automatic
local host launch. It is not used here, and native ordinary profile
remains unavailable. Existing helper packaging/installation scripts
would install or start a normal host at a different runtime; do not
use them for this QA task.

A sandboxed Runner may not be able to read the external private QA
helper bundle or fixture runtime directory before PowerBox selection;
its process temporary directory can differ from the host temporary
directory. Rather than broadening entitlements or assuming sibling
access, the dedicated signed mode is **availability-only**. It
validates sealed manifest metadata (host independently verifies
actual inert helper signature and bytes) but never reads the external
helper from the client or creates a launcher. Native launch is
hard-denied in this mode regardless of ticket/scope or forged renderer
method call. It does not change the stricter existing launch-profile
policy. A launch profile must now explicitly name signed mode
`launch`; this staged product explicitly names `availability-only`.

Native `profile` method is available only for exact separately signed
`com.axis.local.nativeModelQAClient`, true dedicated test gate,
availability-only signed mode, exact signing identifier, pinned
manifest/scope/port/runtime-root config. It returns nonsecret typed
scope and port only; no token, token path, manifest root or arbitrary
configuration. It does not contact host or read credentials.
The signed config is reverified at each authorization/availability
call. Ordinary bundle (even same flag), wrong mode or tampered
signature fails closed.

Native availability-only fixture root must lexically match exact
`/private/tmp/axis-native-qa-http-fixture-XXXXXX` (six alphanumeric
suffix) from the signed config. Lexical-only before picker allows
metadata denial at sandbox boundary without granting anything.
Physical canonical root owner/0700/inode verification and exact
`admin-token` path (0600, owner, one link, stable FD and exact
44 bytes) happen **after** deliberate NSOpenPanel selection,
which must successfully obtain OS read-only security scope.
No bookmark, no fallback path, no real token. Hold that exact selected
file's security scope during bounded native authorization, release
once on cancellation, expiry, background, failure, or deinit.
If sandbox still denies parent metadata after the selected-file OS
grant, stop; actual behavior has not been manually tested.
No permission or entitlement is broadened for this situation.

The alternate `lib/native_qa_availability_harness.dart` entrypoint
uses only a minimal dedicated 3-button view:

1. Explicitly choose fixture token (gets nonsecret signed profile
   first, then asks native authorizeFixture).
2. Explicitly check read-only availability (only after authorization).
3. Clear/cancel.

No normal AxisApp, AxisApi, host launch, token from Dart, startup
profile/network call, automatic retry, or launch function. Background
and close invalidate, late profile callbacks do not open a picker.
Availability proof is native direct HMAC same-connection exact
disposable status. The primary scope is never approved for dispatch.

## One command (NOT RUN)

After independently reviewing and committing all staging source,
invoke from the project only with an exact full reviewed 40-character
Git commit SHA, not a branch or dirty worktree:

```sh
./scripts/stage-native-qa-availability.sh <reviewed-full-commit-sha>
```

Bootstrap refuses links/submodules in tracked tree, creates its own
owner-private /private/tmp stage directory, Git archives that exact
commit into new source copy, runs **staged** orchestrator. No Git push,
untracked/ignored user runtime, existing build output, dist, normal
app or worktree modification. Process-local TMPDIR=/private/tmp only
for staging, never changes user settings. Procedure reproducible from
a pinned commit/toolchain/lock; not a claim of bit-for-bit identical
signed artifacts (UUID, runtime, signature/build timestamps differ).

Orchestrator does all release build work **before** starting a host:
cached pinned local SDK artifacts preflight, offline pub get and
unchanged pubspec.lock hash, release alternate target build in archive
only, no pub install/update by network, no standard host helper.
Flutter tool behavior/artifact cache and actual release build have
not been exercised here; if unavailable or failure, stop rather than
download or switch workflow. No external dependency retrieval is
authorized. Build child lifecycle is owned; interruption preserves
private output if descendant status uncertain.

After release build succeeds, generate and seal **inert signed stub**
only (dummy executable and dummy dylibs; no llama/weights/actual
model implementation). Independently verify exact eight file hashes
and canonical manifest. Create private /private/tmp
`axis-native-qa-http-fixture-XXXXXX` runtime, start actual disposable
managed host at OS-assigned literal loopback port with fixture
controller and no default inventory controller.
Create two distinct synthetic approved-intent IDs in one synthetic
project/session:

- Smoke request's trusted fixture broker approved purely for real
  five local baseline listeners, durable claim, one ticket, original
  native C argument guard unit (never call real probe), and cancel.
  Must observe unknown, no actual helper launch or output.
- Dedicated primary request status must remain not_recorded; no
  prepare, start, ticket or launch. Broker clears approvals after
  smoke, so primary cannot dispatch even if a client tries signed
  mutation. Host scope IDs and manifest digest pinned for read-only
  native verification only.

Synthetic host generates its own random admin-token; Node uses it
privately for fixture HMAC verification and status. Never print
token content, log it, pass it in command arguments, put it in
Dart defines or signed Info.plist. Only **fixture token file path**
may be printed for later explicit user selection.

Seal actual staged Runner copy, with exact bundle ID and test gate,
signed profile scope/port/runtime root/manifest metadata. Narrow
entitlements to exact subset of existing release app permissions:
sandbox, read-only user-selected files, network client only.
No new grants, bookmark, JIT, server, production signing or install.
Strict nested codesign verification. Signed candidate remains in
private stage directory, never opened/installed. Print path and
expiry only; keep disposable host in foreground for bounded 5 minutes
poststage (separate overall 10-minute build/staging window).
Ctrl-C, stop, stdin EOF or deadline closes exact owned host,
drains controller/receivers, awaits axis-closed before cleanup.
Remove only inode/owner-verified allocated roots; interrupted build
or uncertain shutdown preserves private artifacts rather than delete
while any dependent process might be using them. Keep signed staged
app and expiry marker after normal stop; never kill or delete a
possibly manually opened app. Once host closes, expired sealed
scope cannot authenticate another runtime, file no longer exists.

**No automatic open or picker even on success.** A later user
separately approved manual QA would open this exact dedicated
availability-only artifact during the bounded window, click native
selection, choose only printed generated fixture admin-token path,
and observe read-only availability state. No model launch is possible
through this profile/harness. That actual signed Running App/
PowerBox and sandbox proof remains untested; user declined repeat
model and no actual app or native panel was opened.

## Verified source-only tests

- `node --test tests/native_model_qa_launcher.test.mjs tests/native_model_qa_verifier.test.mjs tests/stage-native-qa-availability.test.mjs`: 7/7. Signed inert actual bundle metadata/availability mode (hard launch-denied), lexical descriptor readable without physical root, post-selection root validation rejects absent root, original native ABI/launch profile fake tests, actual disposable native verifier proof/invalidations and selected fixture token symlink/hardlink nofollow, security scope release exactly once in synthetic closure, pure profile exact scope/no token and owned cleanup identity replacement rejection.
- `flutter test test/native_qa_availability_harness_test.dart`: 3/3 widget/controller fake channel tests (no startup I/O/host launch, explicit profile/authorize/check/cancel only, malformed profile and late callback denied). Scoped Dart analyze clean.
- Actual Runner nine Swift files SDK typecheck warnings-as-errors against existing FlutterMacOS framework, independent temporary module cache; Xcode project lint and staging Bash/Node syntax check PASS.
- **Not run:** stage script full release build, signed staged actual Runner, actual staged smoke claim in the orchestrator (existing supervisor/controller disposable smoke tests passed separately), or actual native app/PowerBox. Source-only verification cannot substitute for any of those.
