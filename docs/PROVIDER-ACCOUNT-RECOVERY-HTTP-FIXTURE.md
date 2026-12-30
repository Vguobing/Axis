# Recovery v2 · actual disposable managed HTTP and host restart

**Not a production connector.** The new
`provider-account-recovery-fixture-v2` capability is independent of
`provider-account-fixture-v1`, advertised only by the explicitly created,
privately latched recovery fixture host. Ordinary `start` remains unchanged;
its v1 injected fixture still requires an empty named temp runtime. CLI and
production app never construct a recovery controller. The test-only witness
helper and v2 registry/controller are not included in the packaged helper.

## Separate exact recovery lane

- Exact loopback POST
  `/api/host/provider-account-recovery-v2/{status|begin|add|cancel|reauthorize|disable|revoke|lookup}`
  only; no refresh, remote, browser, proxy or arbitrary paths. Current native
  host-admin bearer + journal header + canonical one-use action HMAC under
  `axis/provider-account-recovery-control/v2` includes exact current host
  instance/port/runtime/journal/nonce/timestamp. v1 proof never authorizes
  these requests. Lookup binds original operation and exact public registry
  binding, including original intent UUID; no mutation confirmation or new
  intent is introduced. Stable recovery identity is owner/runtime/journal and
  original binding, not the instance/port that existed at submission.
- Trusted test controller independently checks live request/owner/scope and
  explicit exact approval. A durable v2 registry claim (and unique native
  attempt burn for binding completion) commits first. Native dispatch gets
  a distinct one-shot authorization and an injected fake binding callback,
  optionally the existing ad-hoc signed native IPC fixture. Its result is
  accepted only while exact live approval/request/attempt are still current.
  The v2 registry atomically commits domain result and exact historical
  receipt. No raw key, internal opaque native credential identifier, private
  evidence, provider amounts or usage in HTTP output.
- Status lists public accounts; lookup only performs exact authenticated v2
  registry recovery. A committed historical result may differ from current
  account status; an absent or claimed intent is unknown, not permission to
  repeat. Explicit cancellation/revocation/expiry cannot rewrite it or prove
  an unknown native save never happened. No auto-replay, refresh or balance.
  Cancellation/close aborts active fixture callbacks; committed historical
  receipts survive response loss and shutdown.

## Controlled separate host process restart

The dedicated `startProviderAccountRecoveryFixture` is only called by the
trusted test harness. It binds loopback before touching any fixture files and
dynamically loads the witness helper. Root must be an actual private owner
0700 direct child of the canonical temp directory named
`axis-provider-account-recovery-http-fixture-XXXXXX`. Two fixed subdirs:
`host/` for the genuine synthetic Axis host token and journal, `registry/`
for the dedicated recovery-v2 registry database. Initial create requires an
empty root and creates exact private files only. The host's normal SQLite
runtime lock is held until controller/native operations and both DB connections
are closed. No normal v1 host startup is modified to support this reopen.

On initial ready the trusted parent holds a witness in memory, including
root/subdir and required token/lock/host DB/provider DB device+inode identities,
token-derived runtime ID, actual journal ID, exact host schema and provider
schema hashes. On explicit reopen a new process receives the exact original
witness through its inherited private test pipe. No HTTP/CLI can submit a
path or reopen permit. Before opening a mutable store the helper checks exact
private file/dir identities, no symlinks/hardlinks/special files, allowlisted
SQLite transient names, all required files already present, existing runtime
lock, read-only exact schema/version/runtime/journal metadata, then checks
again after initialization. Missing files or replaced (even identical bytes)
DBs are denied, not recreated or migrated. SQLite read-only metadata opening
may create its normal WAL/SHM auxiliary files inside these witnessed private
fixture dirs; it makes no logical metadata/domain changes or new core DB.
The new instance ID and port are freshly proven; the original runtime/journal
and recovery DB are retained. On normal shutdown persisted fixture state
remains; the test parent alone removes its exact owned roots after all
processes exit. Crash testing kills only the exact spawned test host.

This in-memory trusted parent witness is a **fixture identity check**, not a
production anti-TOCTOU, physical clone/backup/restore, or same-UID attacker
security proof. It intentionally does not reopen after losing the parent
witness. The newly signed helper fixture uses process-memory fake storage,
not actual persisted Keychain credentials. Host crash after fake storage
therefore verifies durable unknown/attempt burn only, not real orphan key
cleanup. The tests kill the host after its signed fake helper has completed
or before native launch; production crash during live helper execution,
mutual XPC peer identity, signed entitlements and native key storage remain
separate gates.

## Next client slice (design only)

A distinct recovery-v2 client must fresh-prove the exact current host on a
single allowed loopback connection, bind stable runtime/journal/owner, and
write a canonical metadata-only client outbox before any possible mutation
submission. Store action + original public intent fields and digest, never
token, native reference, model, account identity or amount. On restart this
outbox grants no execution authority; only explicit exact authenticated
historical lookup, not status inference or auto resubmit. Confirmed/rejected
receipt may clear the exact durable entry; unknown/error/mismatch persists.
A real fsync/atomic storage boundary must be independently verified; a Dart
file flush alone is not proof of durable directory metadata. Do not reuse or
change the existing production outbox schema to sneak in fixture rows.

## Verification

```sh
node --test tests/provider_account_recovery_http.test.mjs
```

Actual loopback managed fixture host child process, synthetic authoritative
journal and dedicated FULL/WAL recovery-v2 registry; on macOS actual SDK
compiled/ad-hoc signed Swift fake-vault helper. Kill after atomic commit before
HTTP result, after durable claim before domain/native work, and after private
signed fake-native receipt before registry completion; reopen fresh instance
with original witness and perform only read-only exact lookup. Confirmed old
receipt survives later revoke; absent/claimed remains unknown and repeated
attempt cannot launch a second helper. Also wrong witness/missing or replaced
file/nonempty create, default host/direct injection, HMAC nonce/version/scope,
raw paths/headers/extra fields and no refresh. No actual user runtime, account,
Keychain, provider API, external network or model execution.
