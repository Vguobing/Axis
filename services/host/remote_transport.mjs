import https from 'node:https';
import tls from 'node:tls';
import { createHash, timingSafeEqual, X509Certificate } from 'node:crypto';
import { validateRemoteEndpoint } from './remote_pairing.mjs';
import { Fault } from './store.mjs';

// M3b isolated transport contract only. Not imported by the Axis production
// host; no default listener or LAN activation. Optional isolated store bridge.
const BODY_LIMIT = 16 * 1024;
const RESPONSE_LIMIT = 1024 * 1024;
const HEX = /^[0-9a-f]{64}$/;
const ID = '[a-zA-Z0-9-]{1,128}';
const statePath = new RegExp(`^/api/state(?:\\?sessionId=${ID})?$`);
const messagePath = new RegExp(`^/api/sessions/${ID}/messages$`);
const decisionPath = new RegExp(`^/api/actions/${ID}/decisions$`);

export function remoteRoute(method, path) {
  if (typeof path !== 'string' || path.length > 256 || /[\x00-\x20\x7f]/.test(path)) return null;
  if (method === 'GET' && (path === '/api/health' || path === '/api/remote/identity')) return 'public';
  if (method === 'POST' && path === '/api/remote/pair') return 'pair';
  if ((method === 'GET' && statePath.test(path)) ||
      (method === 'POST' && (messagePath.test(path) || decisionPath.test(path) || path === '/api/recovery/lookup'))) return 'approver';
  return null;
}

export function certificateFingerprint(certificate) {
  return createHash('sha256').update(new X509Certificate(certificate).raw).digest('hex');
}
function validHex(value) { return typeof value === 'string' && value.length === 64 && HEX.test(value); }
function validScope(scope, allowTestLoopback) {
  return scope && validateRemoteEndpoint(scope.endpoint, { allowTestLoopback }) !== null &&
    [scope.tlsFingerprint, scope.runtimeId, scope.journalId].every(validHex);
}
function equivalentPin(actual, expected) {
  return validHex(actual) && validHex(expected) && timingSafeEqual(Buffer.from(actual, 'hex'), Buffer.from(expected, 'hex'));
}
function reply(res, status, data) {
  if(res.destroyed||res.writableEnded)return;
  if(res.headersSent){res.destroy();return;}
  let payload = JSON.stringify(data);
  if (typeof payload !== 'string' || Buffer.byteLength(payload) > RESPONSE_LIMIT) {
    status = 500; payload = '{"error":"internal","message":"Remote request outcome could not be confirmed"}';
  }
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store', 'x-content-type-options': 'nosniff' });
  res.end(payload);
}
async function readBody(req) {
  if (req.headers['content-type'] !== 'application/json') throw new Fault(415,'json_required','Use application/json');
  const chunks = []; let len = 0;
  for await (const chunk of req) {
    len += chunk.length;
    if (len > BODY_LIMIT) throw new Fault(413,'too_large','Request body too large');
    chunks.push(chunk);
  }
  try {
    const value = JSON.parse(Buffer.concat(chunks).toString('utf8'));
    if (!value || typeof value !== 'object' || Array.isArray(value)) throw Error();
    return value;
  } catch { throw new Fault(400,'bad_json','Expected JSON object'); }
}

// Scope and invitation providers must be supplied by the authoritative owner,
// never constructed from requests. The fixture uses its assigned ephemeral port.
// This returns an UNBOUND server. Only test code may bind it at this milestone.
export function createRemoteTransport({ key, certificate, getScope, getInvitations, authorize, onApproverRequest, onPairRequest, allowTestLoopback = false }) {
  const fingerprint = certificateFingerprint(certificate);
  const server = https.createServer({ key, cert: certificate, minVersion: 'TLSv1.2', requestTimeout: 10000, headersTimeout: 5000, maxHeaderSize: 8192 }, async (req, res) => {
    try {
      const scope = getScope();
      if (!validScope(scope, allowTestLoopback) || !equivalentPin(fingerprint, scope.tlsFingerprint)) return reply(res, 503, { error: 'scope_unavailable' });
      if (req.headers.host !== new URL(scope.endpoint).host || req.headers.origin || req.headers['sec-fetch-site']) return reply(res, 403, { error: 'origin_denied' });
      const route = remoteRoute(req.method, req.url);
      if (!route) return reply(res, 403, { error: 'route_denied' });
      if (route !== 'approver' && req.headers.authorization !== undefined) return reply(res, 403, { error: 'credential_denied' });
      if (route === 'public') {
        return reply(res, 200, req.url === '/api/health' ? { ok: true, transport: 'synthetic-remote-tls-v1' } : {
          runtimeId: scope.runtimeId, journalId: scope.journalId, tlsFingerprint: fingerprint,
        });
      }
      if (route === 'pair') {
        const invitation = await readBody(req);
        if (scope !== getScope()) return reply(res, 409, { error: 'scope_changed' });
        if (onPairRequest) return reply(res, 201, onPairRequest(invitation));
        // Pure fixture receipt, deliberately not a device or production token.
        const invitations = getInvitations();
        if (['endpoint', 'tlsFingerprint', 'runtimeId', 'journalId'].some(k => invitation[k] !== scope[k]) || !invitations?.consume(invitation)) return reply(res, 401, { error: 'invitation_denied' });
        return reply(res, 200, { accepted: true, synthetic: true });
      }
      if (req.headers['x-axis-journal-id'] !== scope.journalId) return reply(res, 409, { error: 'journal_mismatch' });
      const bearer = req.headers.authorization;
      if (typeof bearer !== 'string' || !/^Bearer [A-Za-z0-9_-]{43}$/.test(bearer)) return reply(res, 401, { error: 'unauthorized' });
      const data = req.method === 'POST' ? await readBody(req) : null;
      if (scope !== getScope()) return reply(res, 409, { error: 'scope_changed' });
      // Re-evaluate the actor after asynchronous body receipt (revocation).
      // A valid administrator credential is explicitly *not* a remote actor.
      const actor = authorize(bearer.slice(7));
      if (!actor) return reply(res, 401, { error: 'unauthorized' });
      if (actor.role !== 'approver' || typeof actor.id !== 'string' || actor.id === 'host-admin') return reply(res, 403, { error: 'role_denied' });
      const result = onApproverRequest({ actor, method: req.method, path: req.url, data });
      if (!result || ![200,201].includes(result.status) || !result.body || typeof result.body !== 'object' || Array.isArray(result.body)) throw Error('Invalid remote result');
      return reply(res, result.status, result.body);
    } catch (err) {
      // Known store errors preserve contract status; unexpected internal
      // errors must remain unknown, not a falsely definite rejection.
      // Deliberately no logs, request-body echoes or credential details.
      if(err instanceof Fault)return reply(res,err.status,{error:err.code,message:err.message});
      return reply(res, 500, { error: 'internal', message: 'Remote request outcome could not be confirmed' });
    }
  });
  return server;
}

// Synthetic Node client (not the Flutter client). Private trust anchor, normal
// IP SAN/CA and validity verification, AND exact SHA256 DER pin. The request
// body is not written/end() until the new authenticated TLS socket emits
// secureConnect. No pooling, redirect following, proxy or plaintext fallback.
export function pinnedRemoteRequest(scope, { certificate, method, path, body, token, allowTestLoopback = false }) {
  if (!validScope(scope, allowTestLoopback) || !remoteRoute(method, path)) return Promise.reject(new Error('Remote request rejected'));
  const url = new URL(scope.endpoint);
  const payload = body === undefined ? undefined : JSON.stringify(body);
  if (payload !== undefined && Buffer.byteLength(payload) > BODY_LIMIT) return Promise.reject(new Error('Remote body rejected'));
  const headers = {};
  if (token !== undefined) headers.authorization = `Bearer ${token}`;
  if (remoteRoute(method, path) === 'approver') headers['x-axis-journal-id'] = scope.journalId;
  if (payload !== undefined) { headers['content-type'] = 'application/json'; headers['content-length'] = Buffer.byteLength(payload); }
  const expected = scope.tlsFingerprint;
  return new Promise((resolve, reject) => {
    const request = https.request({ hostname: url.hostname, port: Number(url.port), path, method, headers,
      agent: false, ca: certificate, rejectUnauthorized: true, minVersion: 'TLSv1.2',
      checkServerIdentity: (_host, peer) => {
        const identityError = tls.checkServerIdentity(url.hostname, peer);
        if (identityError) return identityError;
        const actual = peer.raw && createHash('sha256').update(peer.raw).digest('hex');
        return equivalentPin(actual, expected) ? undefined : new Error('Remote certificate pin mismatch');
      },
    }, response => {
      if (response.statusCode >= 300 && response.statusCode < 400) { response.destroy(); reject(new Error('Remote redirect rejected')); return; }
      const chunks = []; let len = 0;
      response.on('data', chunk => { len += chunk.length; if (len > RESPONSE_LIMIT) response.destroy(new Error('Remote response too large')); else chunks.push(chunk); });
      response.on('error', reject);
      response.on('end', () => {
        try { resolve({ status: response.statusCode, body: JSON.parse(Buffer.concat(chunks).toString('utf8')) }); }
        catch { reject(new Error('Remote response invalid')); }
      });
    });
    const deadline = setTimeout(() => request.destroy(new Error('Remote TLS request timed out')), 7000);
    request.once('close', () => clearTimeout(deadline));
    request.once('error', reject);
    request.once('socket', socket => {
      socket.once('secureConnect', () => {
        // Defense in depth: pin again before any application bytes are queued.
        const peer = socket.getPeerCertificate();
        const actual = peer.raw && createHash('sha256').update(peer.raw).digest('hex');
        if (!socket.authorized || !equivalentPin(actual, expected)) request.destroy(new Error('Remote TLS not verified'));
        else request.end(payload);
      });
    });
  });
}
