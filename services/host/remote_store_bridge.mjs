import { Fault } from './store.mjs';
import { assertRemoteIdentitySchemaVersion } from './remote_device_identity_registry.mjs';
import { RemotePairingInvitations, validateRemoteInvitation } from './remote_pairing.mjs';
import { createRemoteTransport, certificateFingerprint, remoteRoute, parseRemoteHistoryPath } from './remote_transport.mjs';

// Isolated bridge; caller provides actual open AxisStore and an authoritative
// scope provider (stable frozen object once the test listener is bound).
// Nothing here binds sockets. No production host or user-runtime wiring.
export function createRemoteStoreBridge({ store, key, certificate, getScope, allowTestLoopback = false }) {
  let scope = null, invitations = null, closed = false;
  const fingerprint = certificateFingerprint(certificate);
  function currentScope() {
    if (closed) return null;
    // Never serve V1 requests for an explicitly prepared or inconsistent
    // journal, even if an internal caller bypasses the listener manager.
    try {
      assertRemoteIdentitySchemaVersion(store.db);
      if(store.db.prepare('PRAGMA user_version').get().user_version!==2)throw Error();
    } catch { closed = true; invitations?.close(); return null; }
    const candidate = getScope();
    if (!candidate || !Object.isFrozen(candidate) || candidate.journalId !== store.journalId ||
        candidate.runtimeId !== store.runtimeId || candidate.tlsFingerprint !== fingerprint || (scope !== null && candidate !== scope)) {
      if (scope !== null) { closed = true; invitations.close(); }
      return null;
    }
    if (scope === null) {
      invitations = new RemotePairingInvitations(candidate, { clock: store.clock, allowTestLoopback });
      scope = candidate;
    }
    // Scope cannot change during the lifetime of an enrollment listener.
    return candidate === scope ? scope : null;
  }
  function issueInvitation(adminBearer) {
    store.admin(store.auth(adminBearer));
    if (!currentScope()) throw new Fault(503,'scope_unavailable','Remote enrollment scope unavailable');
    return invitations.issue();
  }
  function onPairRequest(data) {
    const current = currentScope();
    if (!current) throw new Fault(503,'scope_unavailable','Remote enrollment scope unavailable');
    if (!data || Object.keys(data).length !== 2 || !Object.hasOwn(data,'invitation') || !Object.hasOwn(data,'name') ||
        typeof data.name !== 'string' || !data.name.trim() || data.name.length < 1 || data.name.length > 64 || /[\x00-\x1f\x7f]/.test(data.name) ||
        !validateRemoteInvitation(data.invitation,{allowTestLoopback})) throw new Fault(400,'invalid_pair','Invalid remote enrollment request');
    if (['endpoint','tlsFingerprint','runtimeId','journalId'].some(k => data.invitation[k] !== current[k]) || !invitations.consume(data.invitation))
      throw new Fault(401,'invitation_denied','Invitation expired, used or invalid');
    // Consume BEFORE issuing. Should DB insertion fail or the reply be lost,
    // the invitation remains used; no automatic credential retry or reissue.
    // Admin may revoke any orphan enrollment and explicitly create a new invite.
    return store.issueRemoteDevice(data.name,current);
  }
  function onApproverRequest({actor,method,path,data}) {
    if (!currentScope() || actor.role !== 'approver' || !actor.id.startsWith('remote-') || remoteRoute(method,path,{historyEnabled:true}) !== 'approver')
      throw new Fault(403,'route_denied','Remote actor or scope denied');
    if (method === 'GET') {
      const history = parseRemoteHistoryPath(path);
      if (history) return {status:200,body:store.workbench.history(history.sessionId,history.beforeSeq,history.limit)};
      return {status:200,body:store.snapshot(actor,new URL(path,'https://127.0.0.1').searchParams.get('sessionId'))};
    }
    if (path === '/api/recovery/lookup') return {status:200,body:store.recovery(actor,data)};
    const message = /^\/api\/sessions\/([a-zA-Z0-9-]+)\/messages$/.exec(path);
    if (message) return {status:201,body:store.workbench.send(actor,message[1],data)};
    const decision = /^\/api\/actions\/([a-zA-Z0-9-]+)\/decisions$/.exec(path);
    if (decision) return {status:200,body:store.decide(actor,decision[1],data)};
    throw new Fault(403,'route_denied','Remote route denied');
  }
  const server = createRemoteTransport({key,certificate,getScope:currentScope,onPairRequest,
    authorize: token => { const actual=currentScope(); if(!actual)throw new Fault(503,'scope_unavailable','Remote scope unavailable'); return store.auth(token,{remoteScope:actual}); }, onApproverRequest,allowTestLoopback,historyEnabled:true});
  const closeEnrollment = () => { closed = true; invitations?.close(); };
  server.on('close',closeEnrollment);
  return Object.freeze({server,issueInvitation,closeEnrollment});
}
