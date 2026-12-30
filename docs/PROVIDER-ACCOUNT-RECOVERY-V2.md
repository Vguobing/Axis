# Provider account mutation recovery · isolated registry v2

This is **not an activated host or client feature**. A new, explicit fixture
factory `createProviderAccountRegistryRecoveryV2` is exported in
`services/host/provider_account_registry_recovery_v2.mjs`. It reuses the
existing SQLite transaction/durability guards and domain validation but
requires its own fresh v2 metadata/schema or an exact v2 reopen. The existing
default v1 factory and v1 database are unchanged; neither version opens the
other or migrates a user store. No real database, account, provider, token,
Keychain or native process is used. The v2 facade has no balance read/consent,
private credential lookup or legacy direct mutation methods.

## Stable recovery identity and execution boundary

- Authenticate the current local admin with an exact actor/runtime/journal
  context supplied by a trusted host. Future HTTP must fresh-prove the new
  instance at the same runtime/journal before lookup. A persisted intent is not
  authentication or approval. The fixture callback does not establish an
  actual host instance's identity, entrusted to future host integration.
- Stable binding is an exact ordered action-specific public request and
  intent UUID, plus authenticated owner/runtime/journal. Begin binds provider;
  reauthorize/disable/revoke bind account and expected epoch; cancel also binds
  attempt; binding completion also binds attempt and authorization expiry.
  Canonical JSON and SHA-256 digest both persist; no raw key, native opaque
  credential reference, provider response, balance or model usage in recovery.
- `claim(context, operation, binding)`: independently checks explicit
  exact approval and authenticated owner, and commits a durable claim before
  any domain mutation. Binding completion additionally commits a **unique
  attempt burn** (attempt ID + exact account + epoch + intent ID) in the same
  transaction. A new intent UUID cannot reuse that attempt. Both changes
  roll back together on failure. Only after commit is an immutable,
  process/registry-object-identity ticket minted in memory. JSON serialization,
  another connection, or process restart cannot reconstruct execution authority.
- `authorizeNativeDispatch(context, ticket)`: binding-only, separately
  consumes a one-use in-memory dispatch authorization even on failure;
  revalidates the exact outstanding durable claim, authenticated owner,
  explicit current approval, pending account/attempt/epoch and both expiries.
  Returns exact metadata only after the monotonic clock transaction commits.
  A future private IPC adapter must check live current scope/lifecycle
  before/after its own operation. This function does not invoke native code.
- `execute(context, ticket, privateEvidence?)`: consumes the in-memory
  ticket before domain work; binding completion requires the separate
  dispatch authorization and exact trusted native evidence callback. Only the
  existing private binding table can receive the synthetic opaque credential
  identifier, never the recovery journal/ticket/receipt. The domain change,
  existing applied-intent row and new exact historical receipt commit in a
  single SQLite transaction. A failure rolls domain changes back to the
  savepoint. A **pure local** state/attempt/capacity denial can record a durable
  rejection only after rollback and exact current owner/approval recheck;
  native completion is never durably rejected merely from a failed receipt.
  Any uncertain native, database or permission failure remains a claim/unknown.

## Explicit read-only lookup

`lookup(context, operation, binding)` uses a read transaction, checks exact
schema, same durable SQLite identity/PRAGMAs, current owner, runtime/journal
and clock high-water, and validates stored canonical binding and original
receipt. It does not update last_seen or domain state, accept a new intent,
call native verification or trigger a provider query. Clock rollback denies
lookup; this read-only path does not write the separate persisted clock
fault marker. Existing mutation/high-water operations retain their clock
fault behavior.

- **confirmed**: a matching durable terminal receipt and applied intent row;
  immutable *historical* result, not current account authorization.
- **rejected**: narrowly audited, rollback-proven pure local no-effect record.
- **unknown**: no exact record, wrong owner/operation/binding, or claimed
  without terminal evidence. It is not safe to replay or mint a new attempt
  merely because of absence. Mismatched lookups reveal no other owner's proof.
  Corrupt/missing terminal evidence or invalid current scope is unavailable,
  never guessed from current account/attempt state.

An original add may historically confirm enabled, while the selected account
is now revoked or at a later epoch; revocation/expiry/cancel do not rewrite
the historical receipt or turn an unresolved claim into rejected. A lost
native result can leave a credential orphan; explicit cancellation only
retires local authorization, never proves a native save did not occur and
never deletes a real key. Physical backup/clone/rollback cannot be proved
safe by a schema marker. Fixture recovery does not address real native
storage orphan reconciliation or distributed transaction atomicity.

## Remaining integration gates

A later **default-off** disposable HTTP route must authenticate exact lookup
scope and provide typed client recovery, with metadata-only client write-ahead
outbox saved before submission and no automatic replay on startup. It must
preserve the claim ticket privately and dispatch gates around native IPC; no
renderer-provided ref or key. Separate actual signed native peer trust,
private Keychain group, explicit user consent and provider authorization
remain independent. Balance query recovery is separate: a consumed balance
consent never proves actual provider/transport success or charges. No saved
numeric amount in mutation recovery.

## Verification

```sh
node --test tests/provider_account_registry_recovery_v2.test.mjs tests/provider_account_registry.test.mjs
```

Actual temporary SQLite FULL/WAL files and independent connections, actual
child process exits after committing both local-domain and native-attempt
claim, exact scope/owner/change checks, no serialized execution authority,
reopen/late cancel/revocation/expiry/approval-loss, distinct accounts and
epoch, native validation failure and rollback-proven local rejection,
corruption and read-only clock denial, legacy schema untouched. All secret
references in tests are synthetic and no actual native or external service is
called.
