// Explicit V2 local administrator read model. Never migrate the database,
// infer identity from names, open a listener, or expose keys/token hashes.
// Authentication and the exact per-instance request proof are also enforced
// by the caller's local-only remote-control gate.
import { Fault } from './store.mjs';
import { createDurableRemoteDeviceIdentityRegistry, REMOTE_RENEWAL_FIXTURE_VERSION } from './remote_device_identity_registry.mjs';

const TABLE='axis_remote_device_identity_v2',TTL=86_400_000,MAX_DEVICES=1000;
const actor=v=>typeof v==='string'&&/^remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.exec(v)?.[0]===v;
const hex=v=>typeof v==='string'&&/^[0-9a-f]{64}$/.exec(v)?.[0]===v;
const time=v=>Number.isSafeInteger(v)&&v>=0;
const label=v=>typeof v==='string'&&v.length>0&&v.length<=64&&!/[\x00-\x1f\x7f]/.test(v)&&v.isWellFormed();
const deny=()=>{throw new Fault(409,'remote_device_list_unavailable','Verified V2 device list unavailable; refresh and review');};

export function readRemoteDeviceAuthorizationsV2(store,bearer){
  store.admin(store.auth(bearer));
  try {
    return store.transaction(()=>{
      // Reuse the exact durable registry's schema/row verifier. This is
      // read-only and does not create or prepare the table if absent.
      const version=store.db.prepare('PRAGMA user_version').get().user_version;
      if(version!==3&&!(version===REMOTE_RENEWAL_FIXTURE_VERSION&&store.remoteCredentialRenewalFixture===true))deny();
      createDurableRemoteDeviceIdentityRegistry(store).close();
      const observedAt=store.clock();
      if(!time(observedAt))deny();
      // A single consistent snapshot; no local/demo pairing actors. The
      // LEFT JOIN preserves every pre-existing and revoked remote actor.
      const rows=store.db.prepare(`SELECT d.id,d.name,d.role,d.created_at,d.expires_at,d.revoked_at,
        i.actor_id,i.credential_issued_at,m.value AS scope_digest
        FROM devices d LEFT JOIN ${TABLE} i ON d.id=i.actor_id
        LEFT JOIN axis_metadata m ON m.key='remote_scope:'||d.id
        WHERE substr(d.id,1,7)='remote-' ORDER BY d.created_at,d.id LIMIT ?`).all(MAX_DEVICES+1);
      // No silently truncated list. A future pagination contract is needed
      // for installations with more than 1000 historical remote actors.
      if(rows.length>MAX_DEVICES)deny();
      const devices=rows.map(r=>{
        const enrollmentVersion=r.actor_id===null?1:2;
        const issued=enrollmentVersion===1?r.created_at:r.credential_issued_at;
        if(!actor(r.id)||r.role!=='approver'||!label(r.name)||!hex(r.scope_digest)||
           !time(r.created_at)||!time(issued)||issued<r.created_at||issued>observedAt||
           !time(r.expires_at)||r.expires_at-issued!==TTL||
           (r.revoked_at!==null&&(!time(r.revoked_at)||r.revoked_at<issued||r.revoked_at>observedAt)))deny();
        // This is a credential lifecycle state at host time, NOT presence,
        // connectivity, network scope or actual current transport eligibility.
        return {id:r.id,name:r.name,role:r.role,enrollmentVersion,
          createdAt:r.created_at,credentialIssuedAt:issued,expiresAt:r.expires_at,
          revokedAt:r.revoked_at,authorizationState:r.revoked_at!==null?'revoked':
            r.expires_at<=observedAt?'expired':'active'};
      });
      return {pairingVersion:2,runtimeId:store.runtimeId,journalId:store.journalId,observedAt,devices};
    });
  } catch {
    // No database internals, names or secrets in the response.
    deny();
  }
}
