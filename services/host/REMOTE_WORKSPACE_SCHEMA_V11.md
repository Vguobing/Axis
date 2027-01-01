# Remote Workspace: independent schema 11 migration source

**Status: source-only, not enabled for ordinary products.** Schema 10 remains
the explicitly isolated renewal fixture. This slice does not open or migrate a
real user runtime, add a startup/CLI/API route, grant permissions, or activate
a listener. Ordinary AxisStore still refuses schema 11. The portable production
native-attestation gate stays hard-disabled. No signing/attestation is implied.
The exported real prepare/apply/verify migration entries now hard-deny
workspace_v11_native_db_identity_unavailable before looking at a caller's
store/path: Node DatabaseSync.location('main') is path text, not an actual
SQLite main-file FD/VFS identity witness. Pre/post lstat is not a replacement.

## Exact schema and authority

- Only the reviewed, exact ordinary schema 2 / schema 3 structures and allowed
  metadata are accepted. Foreign keys, integrity, journal identity and V2
  device rows must agree. Unknown/fixture versions, altered structures, partial
  product/fixture markers and unsupported data are denied, not repaired.
- Schema 2 adds the existing V2 installation identity table/marker; schema 3
  preserves its exact existing actor/key/generation binding. Both receive the
  shared single-session grant, one-use burn and origin-receipt tables, all
  initially empty. The v11 product marker and persistent clock are independent
  of v10 renewal fixture metadata. No V1 actor, token, scope, message, event,
  request receipt, project/session or SQLite sequence is rewritten.
- One SQLite BEGIN IMMEDIATE contains all DDL, the product marker and clock,
  version 11 and final integrity, exact schema/identity and original-row
  preservation checks. If any check fails, SQLite rolls it back.
- Product marker contains exact source version/schema/data digests, migration
  ID, backup hash/file identity, owner runtime/journal and runtime root/DB/token/
  lock inode/device path evidence in the disposable test. It is not native
  SQLite FD identity. Known older ordinary hosts refuse business open of
  version 11, but their constructors may set WAL before version rejection:
  no zero-disk-touch downgrade claim. A future production startup/version
  gate must block the older binary before it opens the file. Current
  ordinary/fixture registry also rejects partial v11 metadata.
- The durable clock begins at the confirmed migration time, no earlier than
  persisted authorization, event and workbench timestamps. Previous v2/v3
  clock observations not persisted by those versions cannot be reconstructed.

## Explicit source migration contract

Not callable on an external store or user path. The only executing source
mechanics are the module's explicitly named createWorkspaceMigrationV11SourceTest
factory, which self-creates a private temporary ordinary SQLite journal and
holds its real runtime lock. A WeakMap-branded test scope owns the proposal.
Its private resume descriptor (random capability whose hash is stored in the
self-created temporary parent marker, exact root/file/path identities) lets
an independent test process reacquire the lock on that same test journal.
This is not adversarial same-user protection or production/native authority.
No arbitrary caller path/store, fixture listener or fixture flag is admitted.
The test checks current synthetic admin secret against its private token,
root (0700), DB/token/lock files (0600, regular, non-symlink, one link, same
device) and current OS-held lock. Existing permissions are not changed.

1. The private test facade's prepare() prepares only a private backup and
   an in-memory one-use proposal. O_EXCL
   0600 backup, VACUUM INTO, file and directory fsync, exact inode, streamed
   SHA-256 and read-only SQLite integrity/FK verification. Ordered typed-row
   digest includes all original tables (including sqlite_sequence), compares
   source before, backup, source after, and actual source again at commit.
   Source content and credentials are not returned or logged. Limits are
   one million source rows and 8 GiB file/backup size; larger inputs require
   separately reviewed migration. Failed preparation leaves any backup
   artifact for owner review, not automatic deletion.
2. The private test facade's apply(plan,confirmation) requires
   exact confirmation {confirm:true,migrationId,sourceVersion,targetVersion,
   runtimeId,journalId,sourceSchemaDigest,sourceDataDigest,backupSha256} of the
   specific proposal. The private plan is consumed once, expires after five
   minutes using both private monotonic hrtime and wall clock, and cannot
   be reconstructed, replayed or applied if source, lock,
   owner token, DB/path identity or verified backup have changed. The
   transaction verifies both data and backup before committing. Successful
   migration retires (closes) the old live AxisStore while the caller still
   holds the lock, and verifies the persisted v11 journal read-only. An
   uncertain commit also retires the private test scope. Before COMMIT
   attempt the facade becomes irreversibly retired. Unconfirmed close
   poisons that scope; it denies further facade operations and refuses to
   release its OS lock until the test supervisor ends the process. This is
   not proof that arbitrary cached raw JS database references are invalidated:
   actual production requires native host quiescence and irreversible
   retirement/process termination before it can admit any migration.
   No restore is allowed on an uncertain/new journal.
3. The private test facade's verify() provides read-only source evidence
   under an independently acquired actual lock. Validates test runtime/
   journal/token/root/DB/lock path identities, exact schema and private
   backup from the marker. It additionally requires current ordinary typed
   row digest identical to the marker source digest; the clock cannot have
   advanced; grant, burn and origin tables are empty; if source was v2 the
   new installation-identity table must also remain empty. This is only a
   zero-business-write source verifier, not a generic product-open gate.
   No v11 AxisStore open or business write is provided. It can observe committed WAL after process
   termination; it never deletes SQLite sidecars or silently restores a DB.
   Return explicitly sets productionAllowed, listenerAllowed, writeAllowed
   false.

## Rollback and recovery rules

The backup is a verified **pre-migration** snapshot, not permission to
overwrite the database. No restoration API exists in this source slice.
Before any v11 business write, a separate explicit owner-reviewed recovery
could assess whether reverting to that exact backup loses data/revocation/
credential changes, after stopping all listeners/hosts and preserving the
v11 journal. After any v11 activity or uncertain burn, a binary downgrade
must not restore that snapshot over current data; use forward correction or
separately reconciled owner-controlled export/recovery. Never reconstruct
unknown effects, repeat a burned request, or merge fixture schema 10.

Same-owner privileged file/database tampering and arbitrary exact clones are
not magically prevented by a schema version: this source evidence binds
actual local file identities and private backup, not signed native identity
or cross-machine authority. A new/relocated DB or token requires separately
verified owner recovery; do not automatically update provenance. Replaced
backup or lost runtime identity causes a denial, not repair.

## Before production activation

- Admit ordinary v11 only through the actual signed/managed host and its
  runtime lock, durable descriptor and current native/owner proof (no fixture
  flag or caller boolean). The SQLite connection doing migration must be
  owned by that authority with an actual trusted main-file FD/VFS identity
  witness, not a pathname check; it must quiesce all old local/remote API and
  cached DB references, poison the old host before COMMIT attempt and stop
  its process holding the runtime lock if closure is not confirmed. Add
  explicit local HMAC prepare/start/grant/revoke control operations and an owned listener profile with exact private
  interface, certificate, pinned scope, runtime/journal and live generation.
- Never reopen the old broad V2 routes: their state snapshot returns all
  projects/actions/events. A real product must filter state/history to the
  one granted session and expose a distinct credential-status/write capability.
  The existing native outbox cannot dispatch until this actual profile and
  authorization are verified. Automatic renewal is a separate security gate;
  do not infer it from this marker or import the fixture grant.
- Verify native digest/receipt agreement, stale/revoked generation and
  cross-process recovery on disposable production-compatible runtime first,
  then explicit owner review before actual user migration/device use.

New tests use only self-created ordinary v2/v3 databases and private temporary
files, no fixture flags or network. They verify exact data preservation,
backup failure and source drift, owner/lock/plan denial, transactional DDL
rollback, ordinary reopen denial, post-COMMIT uncertainty, real child death
after COMMIT before close, independent read-only process validation and
replaced runtime/backup denial. They also verify hard denial of real
caller-owned migration entries, private test descriptor rejection, monotonic
expiry, changed ordinary rows/new guard and installation activity, and a
deliberately failed close where another actual process cannot acquire the
runtime lock until the poisoned test process stops. User's actual DB
compatibility has not been read or tested.
