# Standalone Mac native QA launch adapter

`apps/axis_client/macos/Runner/AxisNativeModelQALauncher.swift` is a
standalone source slice. It is **not** in the Xcode target or registered
as a production Flutter channel. Default construction is disabled.
No actual native app, model, shell, live host, device or user data was
accessed or launched by this slice.

## Native trust boundary

The trusted install manifest fixes the private dedicated QA root
`/private/tmp/axis-local-model-qa.XXXXXX`, signed bundle ID with exact
light-fixed UUID, exact eight content hashes and canonical manifest
digest. This matches the actual host adapter's current temporary QA
manifest, not an arbitrary URL. Swift independently walks exactly the
sealed tree, no extra files/dirs, symlinks, group/other-writable paths
or unexpected owner. The private root is 0700 and canonical Darwin
realpath (Foundation URL symlink normalization is not used as identity).
Reading each known file uses bounded size, O_RDONLY|O_NOFOLLOW|
O_NONBLOCK, inode/size/mtime/ctime checks before+after and SHA256.
Info.plist is separately bounded to 64 KiB and hash-checked, profile and
receipt marker fixed. Security.framework verifies strict nested/all
architecture signature, exact signing identifier and exact two true
entitlements (app-sandbox, read-only user-selected file).
The entire native identity is rechecked after explicit confirmation
and immediately before open. This is temporary ad-hoc QA provenance,
not hostile same-user tamper resistance, notarization or production
installed bundle verification.

The expected scope is supplied only by a future trusted native client
that has independently authenticated the current managed host and
tracked its approved exact request. Strict ticket fields are the signed
bundle ID, manifest digest, scope, expiry and exactly six string args:
canonical four ephemeral ports (1024-65535), the original unmodified
native helper's exact private Unix socket path
`/private/tmp/axis-offline-probe.XXXXXX/proxy.sock` and 64 lowercase-hex
nonce. Verify the private socket's owner, permissions and inode with
its directory before/after confirmation; never connect from launcher.
No command, prompt, model or arbitrary URL is accepted. Scope includes
runtime/instance/journal IDs, real host-admin, canonical project/session
UUIDs, request/approval IDs and fixed model ID, digest, byte size,
fixed prompt digest and manifest digest. A ticket only compares equal
to the trusted caller's exact scope. Maximum remaining TTL 120 s;
wall and process monotonic elapsed checks before/after confirmation
and verification, and at callback. Reuse of request, approval or
nonce rejected (bounded 64 attempts), even after cancellation.

The default native confirmation uses NSAlert with explicit local
Chinese action, followed by the separate helper's own explicit
read-only model picker and fixed Step 3 run button. Default opener
uses **only** NSWorkspace.openApplication on the manifest's fixed URL,
with six known args, no running substitution, new instance, and
checks returned bundle identity/path. Completion is launchRequested
or launchUnknown, never inference completion. Cancellation, stale scope,
expiry or missing/late callback does not retry, stop, kill, or assert
the helper ran. Native completion is exactly once, and late callbacks
are ignored. A 10 s callback deadline is separate from ticket TTL.
Dependency-injected confirmation/opener/clock are trusted test hooks,
not a network/Flutter API.

## Required integration still absent

1. Build/package a reviewed, signed native QA helper and trusted
   manifest with fixed path in the signed outer desktop distribution.
   Update dedicated QA-root policy to that precise install location
   with outer+inner verification and normal platform signing/provenance;
   never substitute runtime-supplied hashes. Current source validates
   temporary QA root only. Verify actual sandbox access from desktop;
   if denied, stop rather than broadening permissions or using shell.
2. Add a separately capability-gated native Flutter channel in the Mac
   window only after managed host verification and explicit owner
   approval. It must bind the typed trusted scope and ticket to the
   fresh authenticated runtime/instance/journal proof, not accept
   caller-provided `isCurrent=true`. Retain runtime proof/decision
   context independently and revoke when host, journal, approval or
   scope changes. HTTP HMAC remains current actor/approval/action
   bound; no remote/browser native launch capability.
3. Native owner sees explicit confirm; launch one fixed helper.
   If cancelled, stale, expired or uncertain, call exact host cancel/
   status (not automatic retry). Source currently has no UI/host
   bridge to send that cancellation. Host's live receiver heartbeat
   and authoritative terminal journal remain the execution evidence;
   launchRequested alone is never a completed run.
4. Only after explicit owner authorization and a verified disposable
   full stack can actual end-to-end native launch/PowerBox/probes/run/
   receipt be tested. Strict quality gate still failed on two prior
   real helper runs; no new actual inference or quality claim here.

## Verification

`node --test tests/native_model_qa_launcher.test.mjs tests/native_model_qa_admin.test.mjs tests/native_model_supervisor.test.mjs`
15/15 passed. The native Swift file is compiled by macOS SDK with
warnings-as-errors into a standalone unit executable. Tests separately
build/sign a synthetic stub app (never execute it), verify actual
Security.framework signature, entitlements, manifest and inode checks,
and create a real temporary Unix socket only for path/owner verification
(no connection). All native opens/confirmations use fake callbacks.

Tested default disabled, one fake open, exact scope/approval/request/
nonce, replay, wrong fields and paths, rejected arbitrary extras,
expiry, revoked scope, explicit denial, cancellation/late callback,
post-confirm socket permission change and signed plist tampering. Actual
production NSWorkspace launch and desktop sandbox/PowerBox behavior
remain untested. Existing managed HTTP/supervisor fixture regression
tests stay passing. No source integration or package install occurred.

## Dormant Runner and typed client source integration

The two native Swift files are now included in the actual Runner
PBXSourcesBuildPhase and `MainFlutterWindow` registers
`axis/native-model-qa`. The running product is deliberately **unavailable**:
Main supplies **no trusted native verifier**. The channel immediately
returns unavailable before reading configuration, manifest or any
credential. No Info.plist gate, entitlement, native token read,
known-user bookmark restoration or production launcher was enabled.

The optional native config accepts only the dedicated signed test bundle
ID `com.axis.local.nativeModelQAClient`, exact boolean
`AxisNativeModelQATestEnabled`, signed embedded
`AxisNativeModelQATestManifest` (fixed root, bundle ID, canonical digest,
eight hashes), `AxisNativeModelQATestScope` (exact pinned runtime/
instance/journal/project/session/request/approval/model/prompt fields)
and `AxisNativeModelQATestPort`. Strict nested outer signature and
independent manifest verification are required. It also requires a
future injected **native-only** verifier of the pinned dedicated
disposable host, not a Flutter argument, arbitrary renderer boolean
or reused real user's remembered credential. Native-only verifier
must be deliberately implemented and independently authorized later.
Availability is not a proof from signed config alone. Future launch
requires fresh trusted verifier, native explicit confirmation, second
fresh verifier, unchanged pinned identity and foreground generation
before one fixed opener. Pending one-shot callback invalidated on app
resign/close, cancellation or timeout; no automatic launch or retry.

`lib/native_model_qa.dart` contains strict typed fixed HMAC scope, receipt
and ticket parsers (no arbitrary model/prompt/file/command); quality
failure remains distinct from technical completion. `AxisApi.nativeQA`
requires the actually advertised capability on verified current
instance, real local admin and journal scope. Before each action:
anonymous actual fresh health capability and host/journal challenge
verification, no proxy/redirect, same exact runtime/instance/journal/
port and active scope predicate before bearer/writes and after awaits.
One single-flight request, bounded canonical JSON/response, no automatic
retries; close/identity changes invalidate client generation/sockets.
No capability means no QA route call.

`lib/native_model_qa_channel.dart` provides dormant typed MethodChannel
client and explicit future flow coordinator. Availability must be
true before prepare/start/ticket. Obtaining a ticket does not launch;
separate explicit user action calls native launch once. No user-facing
menu, automatic startup poll, or application lifecycle registration
was added. Future view must explicitly own the coordinator and lifecycle
observer. Any inactive/closed/late scope invalidates ticket/native
callback; best-effort cancel sends the exact original request only
after a fresh proof of the same original host, even if the active
session changed. Never on a different host, never retries claim or
launch; failure leaves unknown. Native launchRequested is not inference
completion.

Actual cross-language disposable HTTP fixture `tests/native_model_qa_dart_fixture.mjs`
uses real managed host with private temporary root, separately approved
synthetic scope and signed stub (not launched). Dart test
`apps/axis_client/test/native_model_qa_test.dart` exercises actual
HMAC/health/proofs, routes, typed ticket and fake native MethodChannel.
6 new Dart tests + 4 existing local model inventory tests passed
(10/10). Includes default no capability, independent explicit
prepare/start/ticket then separate one fake launch, background
cancel/unknown, native unavailable preventing claims, foreign session
denial by actual host, late fake callback after session change
cancelling exact original claim once, adversarial ticket/diagnostic
parser. Fixture host child stops via owned stdin close; no real runtime.

Scoped Dart analyze **no issues**. Signed synthetic Swift test passes,
including actual command-line bundle config gate unavailable; full
actual Runner PBXSourcesBuildPhase's eight Swift files typechecked
with macOS SDK and existing FlutterMacOS framework in a separate
temporary module cache, warnings-as-errors, Xcode pbxproj lint passed.
Full combined Xcode/Flutter assemble is reserved for coordinated
product build (its existing shell phases would compile the mutable
Flutter UI); no app build/installation/launch, real native verifier,
model run, token read or production data change.


### Dedicated fixture verifier integration update

The earlier nil-verifier registration above describes the previous
source stage. Current Runner now includes the dedicated fixture-only
verifier and phase-aware native authorization channel. The ordinary
signed product still returns unavailable before any token access or
host contact because its bundle ID/test profile are absent. No
production Info.plist or entitlement change. See
`NATIVE_MODEL_FIXTURE_VERIFIER.md` for exact separately signed QA
profile, explicit one-time native selection, current scope proofs,
lifecycle/expiry/cancel fences, test evidence, and remaining actual
native picker/launch/model acceptance gates.
