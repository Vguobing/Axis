import https from 'node:https';
import tls from 'node:tls';
import { createHash, timingSafeEqual, X509Certificate } from 'node:crypto';
import { performance } from 'node:perf_hooks';
import { validateRemoteEndpoint } from './remote_pairing.mjs';
import { Fault } from './store.mjs';

// Remote transport is unbound by construction. Only the explicit owner/
// isolated fixture may bind it. The local host's server is never tracked here.
const BODY_LIMIT = 16 * 1024;
const RESPONSE_LIMIT = 1024 * 1024;
const HEX = /^[0-9a-f]{64}$/;
const ID = '[a-zA-Z0-9-]{1,128}';
const statePath = new RegExp(`^/api/state(?:\\?sessionId=${ID})?$`);
const messagePath = new RegExp(`^/api/sessions/${ID}/messages$`);
const decisionPath = new RegExp(`^/api/actions/${ID}/decisions$`);

// Only a concrete bridge with a history handler may opt into this read.
// Match the local route's raw canonical query and safe integer bounds.
export function parseRemoteHistoryPath(path) {
  if (typeof path !== 'string' || path.length > 256) return null;
  const match = /^\/api\/sessions\/([a-zA-Z0-9-]{1,128})\/history\?beforeSeq=([1-9][0-9]{0,15})&limit=([1-9][0-9]?)$/.exec(path);
  if (!match || match[0] !== path) return null;
  const beforeSeq = Number(match[2]), limit = Number(match[3]);
  if (!Number.isSafeInteger(beforeSeq) || limit > 50) return null;
  return {sessionId:match[1],beforeSeq,limit};
}

export function remoteRoute(method, path, {historyEnabled = false, pairingVersion = 1, renewalEnabled = false, credentialOnly = false} = {}) {
  if (![1,2].includes(pairingVersion) || typeof credentialOnly !== 'boolean' || (credentialOnly&&!(pairingVersion===2&&renewalEnabled===true&&historyEnabled===false))) return null;
  if (typeof path !== 'string' || path.length > 256 || /[\x00-\x20\x7f]/.test(path)) return null;
  if (method === 'GET' && (path === '/api/health' || path === '/api/remote/identity')) return 'public';
  // Enrollment protocol lanes are explicitly selected. A v2-only listener
  // cannot fall back to v1 pairing, and the default v1 route never accepts a
  // v2 legacy-bearer bind.
  if (method === 'POST' && pairingVersion === 1 && path === '/api/remote/pair') return 'pair';
  if (method === 'POST' && pairingVersion === 2 && path === '/api/remote/pair-v2') return 'pair';
  if (!credentialOnly && method === 'POST' && pairingVersion === 2 && path === '/api/remote/bind-legacy-v2') return 'pair-legacy';
  if (pairingVersion === 2 && renewalEnabled === true) {
    if (method === 'POST' && path === '/api/remote/renewal/challenge-v1') return 'renewal-start';
    if (method === 'POST' && path === '/api/remote/renewal/complete-v1') return 'renewal-complete';
    if (method === 'GET' && path === '/api/remote/credential-v1') return 'credential-status';
  }
  // Identity-only mode does not inherit any ordinary workspace route.
  if (credentialOnly) return null;
  if (historyEnabled === true && method === 'GET' && parseRemoteHistoryPath(path)) return 'approver';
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
// Admission is charged at TCP acceptance, before expensive TLS or parsing:
// one request per admitted socket bounds public, authenticated and invalid
// attempts alike. Separate pair budget prevents invitation guessing bursts.
const DEFAULT_LIMITS = Object.freeze({
  maxSockets: 48, maxPerSource: 8, maxSources: 256,
  handshakeMs: 4000, headersMs: 5000, requestMs: 10000,
  globalBurst: 160, globalPerSecond: 64,
  sourceBurst: 48, sourcePerSecond: 8,
  pairBurst: 8, pairPerSecond: 0.2, globalPairBurst: 32, globalPairPerSecond: 2,
  sourceIdleMs: 120000,
});
const transports = new WeakMap();
function limitsFor(overrides, allowTestLoopback) {
  if (overrides === undefined) return DEFAULT_LIMITS;
  if (!allowTestLoopback || !overrides || typeof overrides !== 'object' || Array.isArray(overrides) ||
      Object.keys(overrides).some(k => !Object.hasOwn(DEFAULT_LIMITS, k))) throw TypeError('Invalid remote capacity configuration');
  const value = { ...DEFAULT_LIMITS, ...overrides };
  for (const [key, n] of Object.entries(value)) {
    if (!Number.isFinite(n) || n <= 0 || n > DEFAULT_LIMITS[key] ||
        (!key.endsWith('PerSecond') && !Number.isSafeInteger(n))) throw TypeError('Invalid remote capacity configuration');
  }
  return Object.freeze(value);
}
function bucket(burst, rate, now) { return { burst, rate, tokens: burst, at: now }; }
function refill(b, now) {
  b.tokens = Math.min(b.burst, b.tokens + Math.max(0, now - b.at) * b.rate / 1000);
  b.at = now;
}
function charge(local, global, now) {
  refill(local, now); refill(global, now);
  if (local.tokens < 1 || global.tokens < 1) return false;
  local.tokens--; global.tokens--; return true;
}
function peerKey(socket) { return socket.remoteAddress + ':' + socket.remotePort; }
function normalizeSource(value) {
  return typeof value==='string' ? value.replace(/^::ffff:/i,'') : '';
}
export function remoteSourceAllowed(value,{allowTestLoopback=false}={}) {
  const source=normalizeSource(value);
  return validateRemoteEndpoint('https://'+source+':1024',{allowTestLoopback})!==null;
}

const framingHeaders = new Set([
  'host','authorization','x-axis-journal-id','content-length','transfer-encoding',
  'content-type','origin','sec-fetch-site','expect','proxy-authorization',
]);
function headerCounts(req) {
  const counts = new Map();
  for (let i = 0; i < req.rawHeaders.length; i += 2) {
    const name = req.rawHeaders[i].toLowerCase();
    if (framingHeaders.has(name)) counts.set(name, (counts.get(name) ?? 0) + 1);
  }
  if (counts.get('host') !== 1 || [...counts.values()].some(n => n > 1))
    throw new Fault(400,'ambiguous_headers','Invalid remote headers');
  return counts;
}
function bodyLength(req, counts) {
  // Only canonical fixed-length JSON bodies from native/Node clients. Reject
  // ambiguous transfer framing rather than accepting a request smuggling path.
  if (counts.has('transfer-encoding') || counts.has('expect'))
    throw new Fault(400,'invalid_framing','Invalid remote request framing');
  const text = req.headers['content-length'];
  if (req.method === 'GET') {
    if (text !== undefined && text !== '0') throw new Fault(400,'invalid_framing','Unexpected request body');
    return 0;
  }
  if (typeof text !== 'string' || !/^[1-9][0-9]{0,5}$/.test(text))
    throw new Fault(400,'invalid_framing','Content length required');
  const length = Number(text);
  if (length > BODY_LIMIT) throw new Fault(413,'too_large','Request body too large');
  return length;
}
// Swift JSONSerialization may legitimately escape "/" while Dart/Node
// encoders do not. A whole-buffer JSON.stringify round-trip would reject
// real native invitations. Instead detect duplicate *decoded* keys before
// dispatch, with bounded nesting and canonical number lexemes; retain valid
// whitespace/Unicode/slash spellings. JSON.parse still validates grammar.
function unambiguousJSON(text) {
  let at = 0;
  function space() {
    while (at < text.length && /[\x09\x0a\x0d\x20]/.test(text[at])) at++;
  }
  function take(ch) { space(); if (text[at] !== ch) throw Error(); at++; }
  function string() {
    space(); const start = at; take('"');
    while (at < text.length) {
      const ch = text[at++];
      if (ch === '\\') { if (at >= text.length) throw Error(); at++; continue; }
      if (ch !== '"') continue;
      const value = JSON.parse(text.slice(start,at));
      // JSON grammar can represent an unmatched UTF-16 surrogate via escape;
      // SQLite/UTF-8 would normalize it, breaking exact content/digest intent.
      for (let i=0; i<value.length; i++) {
        const unit=value.charCodeAt(i);
        if (unit>=0xd800 && unit<=0xdbff) {
          const low=value.charCodeAt(++i);
          if (!(low>=0xdc00 && low<=0xdfff)) throw Error();
        } else if (unit>=0xdc00 && unit<=0xdfff) throw Error();
      }
      return value;
    }
    throw Error();
  }
  function value(depth) {
    if (depth>32) throw Error();
    space();
    if (text[at]==='{') {
      at++; space();
      if (text[at]==='}') { at++; return; }
      const keys=new Set();
      while (true) {
        const key=string();
        if (keys.has(key)) throw Error();
        keys.add(key); take(':'); value(depth+1); space();
        if (text[at]==='}') { at++; return; }
        take(',');
      }
    }
    if (text[at]==='[') {
      at++; space();
      if (text[at]===']') { at++; return; }
      while (true) {
        value(depth+1); space();
        if (text[at]===']') { at++; return; }
        take(',');
      }
    }
    if (text[at]==='"') { string(); return; }
    const start=at;
    while (at<text.length && !/[\x09\x0a\x0d\x20,}\]]/.test(text[at])) at++;
    const literal=text.slice(start,at);
    const decoded=JSON.parse(literal);
    if (JSON.stringify(decoded)!==literal) throw Error();
  }
  value(0);space();
  if (at!==text.length) throw Error();
}
async function readBody(req, length) {
  if (req.headers['content-type'] !== 'application/json') throw new Fault(415,'json_required','Use application/json');
  const chunks = []; let len = 0;
  for await (const chunk of req) {
    len += chunk.length;
    if (len > length || len > BODY_LIMIT) throw new Fault(413,'too_large','Request body too large');
    chunks.push(chunk);
  }
  if (!req.complete || len !== length) throw new Fault(400,'invalid_framing','Incomplete request body');
  try {
    const text = new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(Buffer.concat(chunks));
    const value = JSON.parse(text);
    if (!value || typeof value !== 'object' || Array.isArray(value)) throw Error();
    unambiguousJSON(text);
    return value;
  } catch { throw new Fault(400,'bad_json','Expected JSON object'); }
}

// Stop only managed remote servers. Destroy raw TCP *and* TLS sockets,
// including stalled handshakes invisible to HTTP server.closeAllConnections.
// An unrecognized server (e.g. the local host) must never be closed here.
export function closeRemoteTransport(server) {
  const state = transports.get(server);
  if (!state) return Promise.reject(new TypeError('Unknown remote transport'));
  if (state.shutdown) return state.shutdown;
  state.stopping = true;
  state.shutdown = new Promise((resolve,reject) => {
    server.close(err => {
      if (err && err.code !== 'ERR_SERVER_NOT_RUNNING') reject(err);
      else resolve();
    });
    for (const item of state.sockets.values()) state.destroy(item);
  });
  return state.shutdown;
}

// Scope and invitation providers must be supplied by the authoritative owner,
// never constructed from requests. This returns an UNBOUND server.
export function createRemoteTransport({ key, certificate, getScope, getInvitations, authorize, onApproverRequest, onPairRequest, onLegacyBindRequest, allowTestLoopback = false, limits, historyEnabled = false, pairingVersion = 1, renewalEnabled = false, credentialOnly = false, onRenewalStart, onRenewalComplete, onCredentialStatus }) {
  if (typeof credentialOnly !== 'boolean' || (credentialOnly&&!(pairingVersion===2&&renewalEnabled===true&&historyEnabled===false&&allowTestLoopback===true&&onLegacyBindRequest===undefined&&onApproverRequest===undefined))) throw TypeError('Invalid remote credential-only protocol');
  if (typeof renewalEnabled !== 'boolean' || (renewalEnabled ? !(pairingVersion===2 && allowTestLoopback===true && [onRenewalStart,onRenewalComplete,onCredentialStatus].every(f=>typeof f==='function')) : [onRenewalStart,onRenewalComplete,onCredentialStatus].some(f=>f!==undefined))) throw TypeError('Invalid remote renewal protocol');
  if (![1,2].includes(pairingVersion) ||
      (pairingVersion === 2 && (typeof onPairRequest !== 'function' || (!credentialOnly&&typeof onLegacyBindRequest !== 'function') || getInvitations !== undefined)) ||
      (pairingVersion === 1 && onLegacyBindRequest !== undefined)) throw TypeError('Invalid remote enrollment protocol');
  const capacity = limitsFor(limits, allowTestLoopback);
  const fingerprint = certificateFingerprint(certificate);
  const initial = performance.now();
  const state = {
    sockets:new Map(), sources:new Map(), stopping:false, shutdown:null,
    global:bucket(capacity.globalBurst,capacity.globalPerSecond,initial),
    globalPair:bucket(capacity.globalPairBurst,capacity.globalPairPerSecond,initial),
    destroy(item) {
      clearTimeout(item.timer);
      item.expired = true;
      item.secure?.destroy();
      item.raw.destroy();
    },
  };
  function arm(item, delay) {
    clearTimeout(item.timer);
    item.deadline = performance.now() + delay;
    item.timer = setTimeout(() => state.destroy(item), delay);
    item.timer.unref();
  }
  function live(item, req) {
    if (state.stopping || item.expired || item.raw.destroyed || req.socket.destroyed ||
        req.aborted || performance.now() >= item.deadline) {
      state.destroy(item);
      return false;
    }
    return true;
  }
  function reply(item, req, res, status, data) {
    if (!live(item,req) || res.destroyed || res.writableEnded) return;
    if (res.headersSent) { state.destroy(item); return; }
    let payload = JSON.stringify(data);
    if (typeof payload !== 'string' || Buffer.byteLength(payload) > RESPONSE_LIMIT) {
      status = 500; payload = '{"error":"internal","message":"Remote request outcome could not be confirmed"}';
    }
    if (!live(item,req)) return;
    res.shouldKeepAlive = false;
    res.writeHead(status, { 'content-type':'application/json; charset=utf-8','cache-control':'no-store',
      'x-content-type-options':'nosniff','connection':'close','content-length':Buffer.byteLength(payload) });
    res.end(payload);
    // Keep deadline armed until the underlying raw socket actually closes,
    // covering a peer that stops consuming response bytes.
  }
  const server = https.createServer({
    key, cert: certificate, minVersion:'TLSv1.2', handshakeTimeout:capacity.handshakeMs,
    requestTimeout:capacity.requestMs, headersTimeout:Math.min(capacity.headersMs,capacity.requestMs),
    maxHeaderSize:8192, keepAliveTimeout:1, connectionsCheckingInterval:Math.min(1000,capacity.headersMs),
  }, async (req,res) => {
    const item = state.sockets.get(peerKey(req.socket));
    if (!item || !item.secure || item.requestSeen || state.stopping) { req.socket.destroy(); return; }
    // Never extend an already expired absolute header window just because
    // the parser callback beat an overdue timer on a busy event loop.
    if (!live(item,req)) return;
    item.requestSeen = true;
    arm(item,capacity.requestMs);
    const respond = (status,data) => reply(item,req,res,status,data);
    try {
      if (!live(item,req)) return;
      const counts = headerCounts(req);
      const scope = getScope();
      if (!validScope(scope, allowTestLoopback) || !equivalentPin(fingerprint, scope.tlsFingerprint) || (renewalEnabled&&new URL(scope.endpoint).hostname!=='127.0.0.1')) return respond(503, { error: 'scope_unavailable' });
      if (req.headers.host !== new URL(scope.endpoint).host || counts.has('origin') || counts.has('sec-fetch-site') || counts.has('proxy-authorization')) return respond(403, { error: 'origin_denied' });
      const route = remoteRoute(req.method, req.url, {historyEnabled,pairingVersion,renewalEnabled,credentialOnly});
      if (!route) return respond(403, { error: 'route_denied' });
      if (!['approver','pair-legacy','credential-status'].includes(route) && counts.has('authorization')) return respond(403, { error: 'credential_denied' });
      if (pairingVersion === 2 && ['pair','pair-legacy','renewal-start','renewal-complete'].includes(route) &&
          req.headers['x-axis-journal-id'] !== scope.journalId) return respond(409,{error:'journal_mismatch'});
      const length = bodyLength(req,counts);
      if (route === 'public') {
        const capabilities = [...(historyEnabled === true ? ['history-v1'] : []), ...(pairingVersion === 2 ? ['enrollment-v2'] : []), ...(renewalEnabled ? ['credential-renewal-v1'] : []), ...(credentialOnly ? ['credential-only-v1'] : [])];
        return respond(200, req.url === '/api/health' ? { ok:true, transport:`synthetic-remote-tls-v${pairingVersion}`, ...(capabilities.length ? {capabilities} : {}) } : {
          runtimeId:scope.runtimeId, journalId:scope.journalId, tlsFingerprint:fingerprint,
        });
      }
      if (['pair','pair-legacy','renewal-start','renewal-complete'].includes(route)) {
        if (!charge(item.source.pair,state.globalPair,performance.now())) return respond(429,{error:'rate_limited'});
        // Only this separately named v2 route may carry a prior legacy
        // bearer. Keep it out of the v1 and normal v2 pair handlers.
        let legacyBearer;
        if (route === 'pair-legacy') {
          const bearer = req.headers.authorization;
          if (typeof bearer !== 'string' || !/^Bearer [A-Za-z0-9_-]{43}$/.test(bearer))
            return respond(401,{error:'unauthorized'});
          legacyBearer = bearer.slice(7);
        }
        const invitation = await readBody(req,length);
        if (!live(item,req)) return;
        if (scope !== getScope()) return respond(409, { error: 'scope_changed' });
        if (!live(item,req)) return;
        if (route === 'renewal-start') return respond(200,onRenewalStart(invitation));
        if (route === 'renewal-complete') return respond(201,onRenewalComplete(invitation));
        if (route === 'pair-legacy') return respond(201,onLegacyBindRequest(invitation,legacyBearer));
        if (onPairRequest) return respond(201,onPairRequest(invitation));
        const invitations = getInvitations();
        if (['endpoint','tlsFingerprint','runtimeId','journalId'].some(k => invitation[k] !== scope[k]) || !invitations?.consume(invitation))
          return respond(401,{error:'invitation_denied'});
        return respond(200,{accepted:true,synthetic:true});
      }
      if (req.headers['x-axis-journal-id'] !== scope.journalId) return respond(409,{error:'journal_mismatch'});
      const bearer = req.headers.authorization;
      if (typeof bearer !== 'string' || !/^Bearer [A-Za-z0-9_-]{43}$/.test(bearer)) return respond(401,{error:'unauthorized'});
      const data = req.method === 'POST' ? await readBody(req,length) : null;
      if (!live(item,req)) return;
      if (scope !== getScope()) return respond(409,{error:'scope_changed'});
      if (!live(item,req)) return;
      // Re-evaluate after asynchronous body receipt (revocation).
      const actor = authorize(bearer.slice(7));
      if (!actor) return respond(401,{error:'unauthorized'});
      if (actor.role !== 'approver' || typeof actor.id !== 'string' || actor.id === 'host-admin') return respond(403,{error:'role_denied'});
      if (!live(item,req)) return;
      if (route === 'credential-status') return respond(200,onCredentialStatus(bearer.slice(7)));
      const result = onApproverRequest({actor,method:req.method,path:req.url,data});
      if (!result || ![200,201].includes(result.status) || !result.body || typeof result.body !== 'object' || Array.isArray(result.body)) throw Error('Invalid remote result');
      return respond(result.status,result.body);
    } catch (err) {
      // Unexpected post-dispatch faults are unknown, never falsely rejected.
      // No logs, request-body echoes or credential details.
      if (err instanceof Fault) return respond(err.status,{error:err.code,message:err.message});
      return respond(500,{error:'internal',message:'Remote request outcome could not be confirmed'});
    }
  });
  transports.set(server,state);
  server.maxConnections = capacity.maxSockets;
  server.maxRequestsPerSocket = 1;
  server.prependListener('connection', raw => {
    const now = performance.now(), source = normalizeSource(raw.remoteAddress), peer = peerKey(raw);
    if (state.stopping || (credentialOnly&&(source!=='127.0.0.1'||normalizeSource(raw.localAddress)!=='127.0.0.1'||server.address()?.address!=='127.0.0.1')) || !remoteSourceAllowed(raw.remoteAddress,{allowTestLoopback}) || state.sockets.size >= capacity.maxSockets || state.sockets.has(peer)) { raw.destroy(); return; }
    let entry = state.sources.get(source);
    if (!entry) {
      // Never evict an active source or a still-relevant rate bucket just to
      // admit unbounded new addresses. Idle entries expire monotonically.
      for (const [ip, value] of state.sources) {
        if (value.active === 0 && now-value.seen >= capacity.sourceIdleMs) state.sources.delete(ip);
      }
      if (state.sources.size >= capacity.maxSources) { raw.destroy(); return; }
      entry = {active:0,seen:now,traffic:bucket(capacity.sourceBurst,capacity.sourcePerSecond,now),pair:bucket(capacity.pairBurst,capacity.pairPerSecond,now)};
      state.sources.set(source,entry);
    }
    entry.seen = now;
    if (entry.active >= capacity.maxPerSource || !charge(entry.traffic,state.global,now)) { raw.destroy(); return; }
    entry.active++;
    const item = {raw,secure:null,source:entry,requestSeen:false,expired:false,timer:null,deadline:0};
    state.sockets.set(peer,item);
    raw.once('close',() => {
      clearTimeout(item.timer);
      if (state.sockets.get(peer) === item) state.sockets.delete(peer);
      entry.active--;
      entry.seen = performance.now();
    });
    arm(item,capacity.handshakeMs);
  });
  server.on('secureConnection', socket => {
    const item = state.sockets.get(peerKey(socket));
    if (!item || item.secure || state.stopping || item.expired || performance.now() >= item.deadline) { socket.destroy(); return; }
    item.secure = socket;
    socket.disableRenegotiation();
    arm(item,capacity.headersMs);
  });
  // Node's default 100 Continue or parser errors must not bypass admission.
  server.on('checkContinue',(req,res) => req.socket.destroy());
  server.on('checkExpectation',(req,res) => req.socket.destroy());
  server.on('clientError',(_error,socket) => socket.destroy());
  server.on('tlsClientError',(_error,socket) => socket.destroy());
  server.on('upgrade',(_req,socket) => socket.destroy());
  server.on('connect',(_req,socket) => socket.destroy());
  server.once('listening',() => { if (state.stopping) server.close(); });
  server.once('close',() => { state.stopping=true; state.sources.clear(); });
  return server;
}

// Synthetic Node client (not the Flutter client). Private trust anchor, normal
// IP SAN/CA and validity verification, AND exact SHA256 DER pin. The request
// body is not written/end() until the new authenticated TLS socket emits
// secureConnect. No pooling, redirect following, proxy or plaintext fallback.
export function pinnedRemoteRequest(scope, { certificate, method, path, body, token, allowTestLoopback = false, historyEnabled = false, pairingVersion = 1, renewalEnabled = false, credentialOnly = false }) {
  const route = remoteRoute(method, path, {historyEnabled,pairingVersion,renewalEnabled,credentialOnly});
  if (!validScope(scope, allowTestLoopback) || !route || (renewalEnabled&&(!allowTestLoopback||new URL(scope.endpoint).hostname!=='127.0.0.1'))) return Promise.reject(new Error('Remote request rejected'));
  const url = new URL(scope.endpoint);
  const payload = body === undefined ? undefined : JSON.stringify(body);
  if (payload !== undefined && Buffer.byteLength(payload) > BODY_LIMIT) return Promise.reject(new Error('Remote body rejected'));
  const headers = {};
  if (token !== undefined) headers.authorization = `Bearer ${token}`;
  if (['approver','credential-status'].includes(route) || (pairingVersion === 2 && ['pair','pair-legacy','renewal-start','renewal-complete'].includes(route)))
    headers['x-axis-journal-id'] = scope.journalId;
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
