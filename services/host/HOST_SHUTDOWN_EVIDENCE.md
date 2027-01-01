# Ordinary managed host shutdown evidence

This is a reliability prerequisite, not remote workspace schema-11 migration
authority. No new HTTP/CLI/UI operation or product permission is registered.

## Stop versus process termination

The ordinary launcher/API continues to recognize state "stopped" when the
verified service no longer listens. This is **not** proof of actual child
termination, successful controller/SQLite close, or migration safety.
The stop result exposes exitConfirmed/cleanCloseConfirmed and always
maintenanceAllowed:false. Cross-CLI, legacy, unknown, detached/unowned or
already port-free instances cannot be promoted into actual exit evidence.
No PID discovery, PID signal, process takeover or runtime deletion is used.

The internal stopOwnedForMaintenanceEvidence operation is narrower:

- Only the same live host-manager process that spawned the actual
  ChildProcess may use its private in-memory record, not a PID, status file
  or caller-supplied process assertion. The child sends an exact private IPC
  ready and clean-close receipt for its instance/runtime/journal/port. These
  agree with a fresh HMAC-authenticated host identity; actual exit and close
  events must report code 0, no signal. A missing/unknown close receipt or
  cross-CLI supervisor never counts. IPC disconnect is harmless for ordinary
  detached startup/stop, but cannot confer maintenance evidence.
- After one exact verified stop request and actual owned clean exit,
  independently require the port free and obtain the **same existing**
  SQLite runtime lock (existingOnly, unchanged private root/lock/token inode
  and runtime identity). Keep the lock held in an internal evidence lease
  until the caller explicitly releases it; this is not a probe/release.
  The lease remains maintenanceAllowed:false and migrationAllowed:false.
- This is in-process ownership evidence for the current ordinary host
  implementation, not native signing, SQLite main-file FD attestation or
  authority against privileged same-user code. The signed managed-host
  production gate and actual database connection witness remain independent.

## Managed stop safety

- Synchronously retire local ingress and remote scope on the accepted stop.
  Recheck ingress after awaited HTTP body receipt before any ordinary
  request or pair/control action. Await all actually running HTTP handlers
  as well as socket close; a late body cannot write after retirement.
- Close outcomes of every local controller and owned remote listener are
  retained, not converted from rejection into success. A pending certificate
  acquisition and failed remote transport retirement are not clean closure.
  A certificate provider may still be pending after cancellation of an unbound
  listener; ordinary stop can report the socket closed, but host retirement
  cannot succeed until the provider settles. A rejected transport close is
  different: it leaves sticky `unknown / remote_close_unconfirmed` status
  without scope even after clearing the slot; neither repeat stop nor restart
  can reinterpret it as closed. Legacy strict status parsers reject unknown.
- Only all successful closures, complete request drain, and actual
  SQLite database close (.isOpen false) allow explicit release of the held
  runtime lock and emission of axis-closed. Otherwise emit the unconfirmed
  close event, leave the real lock held while that process lives, disable
  ingress and set the CLI's own nonzero exit code. A process actually ending
  releases its OS lock; it still has no clean-close receipt. Never forcibly
  kill an unknown process, assume port-free means process-dead, or release
  a lock in a finally after an unconfirmed SQLite/controller close.

The new maintenance evidence is deliberately not wired to schema 11. The
actual future signed migration authority must own the SQLite VFS/FD and
fully control the predecessor process, and avoid using any cached JS
store reference. Current tests use only self-created temporary ordinary
host runtimes and controlled child processes, no actual user host or data.
