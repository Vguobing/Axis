# Remote Workspace: independent schema 11 migration source

**Status: source-only, not enabled for ordinary products.** Schema 10 remains
the explicitly isolated renewal fixture. This slice does not open or migrate a
real user runtime, add a startup/CLI/API route, grant permissions, or activate
a listener. Ordinary AxisStore still refuses schema 11. The portable production
native-attestation gate stays hard-disabled. No signing/attestation is implied.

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
  lock inode/device evidence. Known older ordinary hosts refuse version 11;
  current ordinary/fixture registry also rejects partial v11 metadata.
- The durable clock begins at the confirmed migration time, no earlier than
  persisted authorization, event and workbench timestamps. Previous v2/v3
  clock observations not persisted by those versions cannot be reconstructed.

## Explicit source migration contract

Not a callable product feature; the existing host must be quiesced and the
source already owned by its single real runtime lock. Requires current owner
admin secret matching the private token and runtime identity, exact canonical
owner root (0700), DB/token/lock files (0600, regular, non-symlink, one link,
same device) and current OS-held lock witness. Existing permissions are not
changed automatically; unsupported or noncanonical existing layouts deny.
Only ordinary AxisStore schema 2/3 with no fixture flags is accepted.

1. prepareWorkspaceMigrationV11({store,runtimeDir,lock,ownerBearer,confirm:true})
   prepares only a private backup and an in-memory one-use proposal. O_EXCL
   0600 backup, VACUUM INTO, file and directory fsync, exact inode, streamed
   SHA-256 and read-only SQLite integrity/FK verification. Ordered typed-row
   digest includes all original tables (including sqlite_sequence), compares
   source before, backup, source after, and actual source again at commit.
   Source content and credentials are not returned or logged. Limits are
   one million source rows and 8 GiB file/backup size; larger inputs require
   separately reviewed migration. Failed preparation leaves any backup
   artifact for owner review, not automatic deletion.
2. applyWorkspaceMigrationV11({plan,ownerBearer,confirmation}) requires
   exact confirmation {confirm:true,migrationId,sourceVersion,targetVersion,
   runtimeId,journalId,sourceSchemaDigest,sourceDataDigest,backupSha256} of the
   specific proposal. The private plan is consumed once, expires after five
   minutes, and cannot be reconstructed, replayed or applied if source, lock,
   owner token, DB/path identity or verified backup have changed. The
   transaction verifies both data and backup before committing. Successful
   migration retires (closes) the old live AxisStore while the caller still
   holds the lock, and verifies the persisted v11 journal read-only. An
   uncertain commit also retires the old store: no old operation or restore
   is allowed on an uncertain/new journal.
3. verifyMigratedWorkspaceV11({runtimeDir,lock,ownerBearer,expectedJournalId})
   is read-only source evidence under an independently acquired actual lock.
   Validates current exact runtime/journal/token/root/DB/lock identity, exact
   schema and private backup from the marker. No v11 AxisStore open or
   business write is provided. It can observe committed WAL after process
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
  flag or caller boolean). Add explicit local HMAC prepare/start/grant/revoke
  control operations and an owned listener profile with exact private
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
replaced runtime/backup denial. User's actual DB compatibility has not been
read or tested.
