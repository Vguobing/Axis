# Recovery-v2 client and durable metadata-only outbox · disposable fixture

**No production app/AxisApi/workbench/native channel/outbox activation.**
This is a separate typed Dart fixture client for the actual explicitly started
`provider-account-recovery-fixture-v2` host. It is not v1, an account login,
real balance/usage, a provider call, a model selector or a native credential
input flow.

## Exact stable binding and fresh transport

- `ProviderRecoveryEntry` is immutable, canonical metadata: version, fixed
  local host-admin actor, stable runtime/journal, original operation and
  exact action-specific public binding (intent UUID, provider or selected
  account/epoch/attempt/authorization expiry), creation time and the exact
  host-compatible SHA-256 digest. It holds no token, private native
  credential identifier, provider amount/response, model, name or text.
  Duplicate/extra fields, noncanonical serialization and wrong digest fail.
- New host process must supply the exact current host instance/port with
  original stable runtime/journal. Dedicated local HTTP client permits one
  exact loopback TCP socket across anonymous health, host+journal HMAC proof
  and explicit POST. No proxy, redirect, reconnect, v1 downgrade or automatic
  retry. Strict v2 action HMAC binds current instance/port, original intent or
  lookup binding and fresh one-shot nonce. A socket closed after valid proof
  grants no permission to open another credential-bearing connection.
- Response requires exact v2 synthetic source and current scope. Historical
  receipt validates account/epoch/attempt where present, result kind/state,
  exact chronology/authorization expiry at commit and public fields only.
  A historically confirmed binding from before expiry can still be confirmed
  today; a purported commit after its authorization expired cannot. Current
  account status never replaces historical recovery evidence.

## Durable outbox and explicit lookup

`ProviderRecoveryOutboxStore` is a separate **trusted** storage interface.
Its put must commit durably before returning; the fixture implementation uses
an independent SQLite child process (not host DB, not actual client storage).
The test-only root is a private named temp directory; the client retains exact
root/file device+inode witness. Actual SQLite WAL/FULL, exact schema, bounded
canonical entry validation, pre-open read-only metadata check, create file
and directory fsync, and atomic one-shot pending/tombstone updates. Unknown
entry blocks another mutation globally in this fixture, even a new intent UUID.
Terminal tombstone persists so an old resolved intent cannot be submitted
again after losing the process. Main DB and directory identities are checked
before/within transactions; no missing core file recreation on reopen.

- Explicit user-confirmed `submit` must await durable put before any possible
  network mutation. An unsuccessful put acknowledgement is **notSubmitted**
  (no HTTP mutation attempted), but the durable entry may already exist if
  acknowledgement was lost; never infer the outbox empty or auto resend.
  After possible POST, timeout/disconnect/malformed response remains
  unconfirmed. A valid successful POST response is only response evidence;
  it does not remove pending metadata.
- Fresh client after restart loads metadata only. `recover` must target an exact
  existing pending entry with an explicitly current stable scope, then issue
  only exact authenticated **lookup**, never mutation. Unknown/absent/claimed,
  mismatch, unavailable, malformed/expired-at-commit receipt or generic HTTP
  failure retain unresolved metadata. Only an exact confirmed historical
  receipt or narrow durable rollback-proven rejection permits a terminal
  tombstone after storage acknowledgement. Failed storage transition does
  not grant replay; if terminal acknowledgement itself is lost after commit,
  the durable tombstone still prevents resubmission.
- Status independently lists public account metadata. It cannot clear or
  reconcile an outbox entry, including revocation, expiry or a matching
  current status. No background lookup or startup retry. No refresh.

The test fixture store trusts the isolated typed API as its sole normal
terminal-proof caller; its raw test pipe is not a production authorization
boundary. It validates exact metadata/transitions, not server credentials.
A real native outbox channel/storage permission boundary, signed mutual IPC,
actual Keychain profile, explicit provider consent/fees, backup/anti-rollback
and distributed orphan cleanup still require independent design/verification.
The process tests show actual committed temporary SQLite restart behavior,
not proof of physical power-loss or adversarial same-UID durability.

## Verification

```sh
cd apps/axis_client
dart analyze lib/provider_account_recovery_api.dart lib/provider_account_recovery_outbox.dart test/provider_account_recovery_api_test.dart
flutter test --no-pub test/provider_account_recovery_api_test.dart test/provider_account_api_test.dart
```

Actual temporary separate client outbox child process and actual recovery host
child process both killed and explicitly reopened, Dart client reconstructed
with new instance/port and same stable runtime/journal. A commit-lost add
resolves only by lookup; claim-lost/expired unknown stays pending and blocks
retry/new mutation. Confirmed/rejected terminal tombstones survive storage
process restart; invalid outbox witness denied. Fake wrong journal and valid
proof socket disconnect prevent bearer to a new peer; malformed, wrong account/
epoch, expired-at-commit receipt remains unknown across storage reopen. Failed
durable put sends no HTTP; failed terminal write retains pending. Synthetic
client DB inspected for forbidden token/native ref/provider data. The Dart
fixture host uses its fake binding callback; the separate native signed IPC
host tests establish signed synthetic helper evidence, not real credentials.
No actual user database, account, Keychain, API or model call.
