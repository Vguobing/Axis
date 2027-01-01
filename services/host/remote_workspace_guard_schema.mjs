// Shared exact table definitions. Version-specific admission and markers remain separate.
export const REMOTE_WORKSPACE_GUARD_SCHEMA=Object.freeze({
  marker:'remote_workspace_message_internal_v2',grant:'axis_remote_workspace_message_grant_v2',
  burn:'axis_remote_workspace_message_burn_v2',receipt:'axis_remote_workspace_message_origin_v2'});
export const REMOTE_WORKSPACE_PRODUCT_SCHEMA=Object.freeze({version:11,marker:'remote_workspace_message_production_v11',
  clock:'remote_workspace_credential_clock_v11'});
const {grant:GRANT,burn:BURN,receipt:RECEIPT}=REMOTE_WORKSPACE_GUARD_SCHEMA;
export const GRANT_SQL=`CREATE TABLE ${GRANT}(
  singleton INTEGER PRIMARY KEY CHECK(singleton=1),
  grant_id TEXT NOT NULL UNIQUE,
  actor_id TEXT NOT NULL REFERENCES axis_remote_device_identity_v2(actor_id),
  key_fingerprint TEXT NOT NULL,
  scope_digest TEXT NOT NULL,
  project_id TEXT NOT NULL REFERENCES workspace_projects(id),
  session_id TEXT NOT NULL REFERENCES workspace_sessions(session_id),
  generation INTEGER NOT NULL CHECK(generation>=1),
  expires_at INTEGER NOT NULL,
  revoked_at INTEGER
) STRICT`;
// A durable one-use dispatch fence survives a rollback/crash after the host
// accepted an intent. No prompt, credential, retry or executable instruction.
export const BURN_SQL=`CREATE TABLE ${BURN}(
  request_id TEXT PRIMARY KEY NOT NULL,
  origin_grant_id TEXT NOT NULL,
  actor_id TEXT NOT NULL REFERENCES axis_remote_device_identity_v2(actor_id),
  scope_digest TEXT NOT NULL,
  project_id TEXT NOT NULL REFERENCES workspace_projects(id),
  session_id TEXT NOT NULL REFERENCES workspace_sessions(session_id),
  origin_generation INTEGER NOT NULL CHECK(origin_generation>=1),
  digest TEXT NOT NULL,
  created_at INTEGER NOT NULL
) STRICT`;
export const RECEIPT_SQL=`CREATE TABLE ${RECEIPT}(
  request_id TEXT PRIMARY KEY NOT NULL REFERENCES workspace_requests(id) REFERENCES ${BURN}(request_id),
  origin_grant_id TEXT NOT NULL,
  actor_id TEXT NOT NULL REFERENCES axis_remote_device_identity_v2(actor_id),
  scope_digest TEXT NOT NULL,
  project_id TEXT NOT NULL REFERENCES workspace_projects(id),
  session_id TEXT NOT NULL REFERENCES workspace_sessions(session_id),
  origin_generation INTEGER NOT NULL CHECK(origin_generation>=1),
  digest TEXT NOT NULL,
  message_id TEXT NOT NULL UNIQUE REFERENCES workspace_messages(id),
  reply_id TEXT NOT NULL UNIQUE REFERENCES workspace_messages(id),
  event_seq INTEGER NOT NULL UNIQUE REFERENCES events(seq),
  created_at INTEGER NOT NULL
) STRICT`;
