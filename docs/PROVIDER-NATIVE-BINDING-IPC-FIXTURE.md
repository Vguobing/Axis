# Provider account · isolated signed native IPC verification

**Disposable fixture only. No production switch.** The actual managed host
runs with an empty private temporary runtime and a separately injected fixture
controller. Its explicit add operation may call a privately built, ad-hoc
code-signed Swift executable over inherited anonymous pipes. The test executable
uses the existing secure-entry coordinator and credential vault **with an
in-memory fake item API** and a constant synthetic key; it does not instantiate
AppKit UI, use the system Keychain, open a provider connection, launch a model,
or read a real user runtime or account. The test-only code does not enter the
packaged host helper or production app.

## Exact boundaries

- After explicit owner approval, HTTP canonical action HMAC and current
  runtime/instance/port/journal proof, the controller retrieves the exact
  pending registry attempt itself. The third private callback context adds
  attemptExpiry, exact verified host scope, intentId and current-policy closure;
  none comes from untrusted renderer metadata alone. Existing fixture callback
  shape remains compatible; normal runtime startup does not construct this IPC.
- A private test directory, fixed executable basename, exact regular-file and
  directory identity/UID/mode, no symlink, provisioned SHA-256 and strict
  codesign verification are checked before each spawn, and after receipt.
  Fixed argv, private cwd and minimal environment; no user shell, existing CLI
  tokens, provider key or actual Keychain persistent reference in argv/env.
  The child uses only its inherited stdin/stdout, no named public IPC listener.
- Single bounded canonical JSON-array request (ASCII fixed fields; duplicate
  object keys cannot be created) with an independent random session MAC key,
  nonce, exact runtime/instance/port/journal, host-admin owner, DeepSeek,
  account/attempt/credential epoch, registry attempt expiry, explicit local
  authorization expiry, management intent, issuedAt/deadline and fixed action.
  The key is a synthetic IPC HMAC secret on the inherited pipe only, not a
  provider key. Parent closes stdin; helper accepts one exact frame, reads
  bounded input, authenticates and validates all values before constructing an
  attempt. No shell logs/argv contain these values. Swift's actual vault checks
  current exact pending metadata and expiry at prepare, confirm, storage and
  readback, through the existing isolated coordinator and fake item API.
- The single authenticated response binds request hash and nonce, exact status
  and the newly produced opaque `nativecred-...` identifier. Parent verifies
  bytes/MAC and reconstructs the exact private registry evidence from trusted
  request fields. Host retains internal opaque identifiers; HTTP/Dart receives
  only public account metadata, never raw key, hash-of-key, Keychain item tag,
  group, OS persistent reference or even the internal opaque identifier.
  Parent rechecks live owner, approval, request/host identity and exact pending
  attempt before the existing synchronous registry transaction.
- Each exact runtime/journal/attempt/epoch is burned in the adapter before
  spawning. Timeout, caller cancellation, lost reply, validation failure or
  close never launches a replacement child for the same attempt. Explicit
  cancel remains available for registry pending/expired attempts; it does not
  delete a supposed secret. Native post-submission uncertainty stays unknown,
  no automatic reauthorize/rebind or retry. Only this adapter's exact owned
  child process is killed/drained on shutdown; late outcomes are discarded.
  The fixture barrier is bounded and abortable even if its injected callback
  ignores cancellation.

## Evidence is not production trust

Ad-hoc signature + exact artifact hash/path and inherited anonymous pipe
prove this test artifact/session within a controlled harness. A signature on a
path before/after launch is not a signed peer identity, same-UID adversarial
anti-TOCTOU guarantee or an Apple Team-ID trust decision. The fake item API is
process-memory only, so this demonstrates the actual native vault protocol and
metadata receipt, not real persistent Keychain storage across process restart.

Production requires a separately reviewed mutually authenticated signed
native service (e.g. XPC peer audit token + designated requirement/Team ID on
both peers), exact approved entitlements/access group, native secure-input UI
and explicit user consent, trusted current-host policy at both ends,
durable mutation/unknown-receipt reconciliation and orphan cleanup. A new
process/client must not auto-launch or retry pending/unknown attempts.
No external account/provider/API is activated by the fixture. Real balance
broker invocation and fee/account authorization remain independent gates.

## Verification

```sh
node --test tests/provider_native_binding_ipc.test.mjs
```

Actual macOS Swift SDK compile (warnings-as-errors), ad-hoc fixture signing,
real temporary managed host HTTP, authenticated anonymous pipe exchange and
actual coordinator/vault wrapper using only fake memory items. Tests include
default approval denial, same-provider distinct accounts, explicit cancel and
revoke, receipt loss/late cancellation/adapter close after fake native storage
with no registry commit or second child for the attempt, malformed/incorrect
scope/nonce/role/action/epoch/deadline/MAC/reply/reference/framing/oversize,
unsigned/mismatched path/replaced artifact. No real account access.
