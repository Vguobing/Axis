# Remote workspace message V2: internal managed-host slice

**Not a product API.** This code is admitted only into an explicitly prepared
version-10 journal. Version 10 remains the existing isolated credential renewal
schema; ordinary host startup cannot open it. This slice does not register an
HTTP/TLS listener, add a production flag or advertise a feature. It does not
test a real phone or user journal. The existing generic V2 listener is denied
for an internally prepared journal (including partial marker/table state);
ordinary older journals and V1 operations remain unchanged.

## Narrow authority

- A local administrator must explicitly prepare the exact journal with a
  completed private migration backup and grant one exact actor, current
  installation fingerprint, endpoint/pin/runtime/journal, project and session.
  Grant expiry is bounded by credential expiry. This is a narrow local
  grant, not a general project ACL. Renewal permission is not message permission.
  Regrant after generation change/revoke is explicit and may not change the
  actor, project, session, installation fingerprint or scope.
- The internal caller supplies the current frozen trusted scope and journal
  header. The service revalidates current authority in SQLite using the
  existing V2 credential registry and durable v10 clock fence; scope loss
  irreversibly closes this service object.
- The only business effect is existing Workbench text storage and its fixed
  scripted reply, **without a model, file action, approval or command**.

## Internal dispatch grammar

dispatch({method,path,scope,journalId,bearer,body}) is exact; no extra fields.
This is an internal host contract, not a public route.

- GET /api/remote/workspace-credential-v2, body null: current actor/grant,
  session, generation and expiry. No bearer/key/hash output.
- POST /api/remote/workspace-message-v2 body:
  {v:2,grantId,projectId,sessionId,expectedGeneration,requestId,digest,body}.
  Request/grant IDs: 48 lowercase hexadecimal characters. Digest: SHA-256 of
  UTF-8 JSON.stringify(body.trim()) using JS trim semantics, 64 lowercase
  hexadecimal characters. Text max 2000 UTF-16 code units, valid Unicode,
  existing control-character restrictions. No additional metadata.
- POST /api/remote/workspace-message-lookup-v2 body:
  {v:2,grantId,projectId,sessionId,expectedGeneration,originGrantId,originGeneration,requestId,digest}.
  Current valid credential and exact current grant are required even for
  lookup; an older receipt can be read only by the same actor, same scope and
  exact original grant/generation binding. Lookup does not dispatch.

The state is committed only if exact receipt/message IDs, digest, fixed
reply, event and authoritative Workbench request agree. States unknown,
not_recorded and conflict never authorize a new submission of the same
intent, and are not delivery acknowledgements.

## Persistence and failure boundaries

1. In a SQLite BEGIN IMMEDIATE transaction, authenticate exact current
   authority, validate grant/route/intent, and insert one immutable metadata-
   only burn for the unique request key. Commit the burn before effects.
2. Under a fresh BEGIN IMMEDIATE, re-authenticate the same current grant,
   generation and session, then reuse Workbench's existing message/receipt
   and event writers. Atomically commit user message + fixed scripted reply +
   event + existing Workbench idempotency receipt + V2 origin receipt. Never
   repeat a burned key, even when no business rows exist. Capacity fail-closed.
3. Crash/SQLite error after burn leaves it unknown. A duplicate dispatch is
   denied, including across processes. The lookup operation can observe exact
   committed or unknown, never trigger effects. Before a burn is visible,
   transport/commit ambiguity also requires the future native durable per-key
   outbox; this service cannot prove that an absent record permits retry.

The private SQL journal remains the only authority; this is not tamper
protection from privileged same-process/database writers. Real product
admission still requires a production-compatible schema/backup/downgrade
policy, an owner-approved managed listener capability and exact TLS/current
journal integration, independent security review, the native metadata-only
outbox/digest vectors and real device acceptance. No activation is implied
by these source/test results.

## Tests

node --test tests/remote_workspace_message_v2.test.mjs: fresh disposable
SQLite files, real signed V2 enrollment/rotation, exact denial, same-journal
recovery after close/reopen, actual child death after burn, two concurrent
child processes for one key, forced receipt INSERT rollback and revocation
between stages. No listener/network or user data in these new tests.
