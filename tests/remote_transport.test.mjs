import test from 'node:test';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { once } from 'node:events';
import https from 'node:https';
import { RemotePairingInvitations } from '../services/host/remote_pairing.mjs';
import { certificateFingerprint, createRemoteTransport, pinnedRemoteRequest, remoteRoute } from '../services/host/remote_transport.mjs';

const runtimeId = 'a'.repeat(64), journalId = 'b'.repeat(64);
const mobile = 'M'.repeat(43), admin = 'A'.repeat(43);
function certificate(t, ip = '127.0.0.1') {
  const dir = mkdtempSync(path.join(os.tmpdir(), 'axis-synthetic-tls-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const key = path.join(dir, 'key.pem'), cert = path.join(dir, 'cert.pem');
  execFileSync('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-sha256', '-nodes', '-days', '1', '-subj', '/CN=Axis synthetic test', '-addext', `subjectAltName=IP:${ip}`, '-keyout', key, '-out', cert], { stdio: 'ignore' });
  return { key: readFileSync(key), certificate: readFileSync(cert) };
}
async function listen(t, server) {
  server.listen(0, '127.0.0.1'); await once(server, 'listening');
  t.after(() => new Promise((resolve, reject) => server.close(err => err ? reject(err) : resolve())));
  return `https://127.0.0.1:${server.address().port}`;
}
async function fixture(t) {
  const cert = certificate(t); let scope, invitations, current = 1000, active = true, forwarded = [];
  const server = createRemoteTransport({ ...cert, getScope: () => scope, getInvitations: () => invitations,
    allowTestLoopback: true,
    authorize: token => token === admin ? { id: 'host-admin', role: 'admin' } : token === mobile && active ? { id: 'synthetic-mobile', role: 'approver' } : null,
    onApproverRequest: request => { forwarded.push(request); return { status: 200, body: { accepted: true } }; },
  });
  const endpoint = await listen(t, server);
  scope = Object.freeze({ endpoint, runtimeId, journalId, tlsFingerprint: certificateFingerprint(cert.certificate) });
  invitations = new RemotePairingInvitations(scope, { allowTestLoopback: true, clock: () => current });
  const send = (method, path, options = {}) => pinnedRemoteRequest(scope, { certificate: cert.certificate, method, path, allowTestLoopback: true, ...options });
  return { scope, cert, invitations, forwarded, send, advance: ms => current += ms, revoke: () => active = false };
}
// Deliberately act as an uncooperative client for server-side route tests,
// using only the local trusted synthetic certificate, never a real endpoint.
function raw(f, method, pathname, { token, body, extra = {} } = {}) {
  return new Promise((resolve, reject) => {
    const headers = { ...extra };
    if (token) headers.authorization = `Bearer ${token}`;
    if (body) headers['content-type'] = 'application/json';
    const req = https.request(f.scope.endpoint + pathname, { method, ca: f.cert.certificate, headers, agent: false }, res => {
      const chunks = []; res.on('data', x => chunks.push(x)); res.on('end', () => resolve({ status: res.statusCode, body: JSON.parse(Buffer.concat(chunks)) }));
    });
    req.on('error', reject); req.end(body ? JSON.stringify(body) : undefined);
  });
}

test('remote route allowlist disallows admin surfaces and path ambiguity', () => {
  for (const [method, pathname] of [['GET','/api/health'], ['GET','/api/remote/identity'], ['POST','/api/remote/pair'], ['GET','/api/state'], ['GET','/api/state?sessionId=a-b'], ['POST','/api/sessions/a/messages'], ['POST','/api/actions/b/decisions'], ['POST','/api/recovery/lookup']]) assert.ok(remoteRoute(method, pathname));
  for (const [method, pathname] of [['GET','/api/host/identity'], ['POST','/api/host/stop'], ['GET','/api/devices'], ['POST','/api/devices/a/revoke'], ['POST','/api/pair-codes'], ['POST','/api/pair'], ['POST','/api/projects'], ['POST','/api/projects/a/sessions'], ['POST','/api/sessions/a/demo-approval'], ['POST','/api/demo'], ['GET','/api/state?sessionId=a&x=b'], ['GET','/api/state?sessionId=%61'], ['GET','/api/state/'], ['GET','/api/state\n'], ['GET','https://127.0.0.1/api/state'], ['POST','/api/actions/a/decisions/'], ['PUT','/api/actions/a/decisions']]) assert.equal(remoteRoute(method, pathname), null);
});

test('trusted exact pin, scoped invitation accepted once, expiry/reissue/cross-scope denied', async t => {
  const f = await fixture(t);
  assert.equal((await f.send('GET','/api/health')).status, 200);
  assert.deepEqual((await f.send('GET','/api/remote/identity')).body, { runtimeId, journalId, tlsFingerprint: f.scope.tlsFingerprint });
  const invite = f.invitations.issue();
  assert.equal((await f.send('POST','/api/remote/pair',{ body: { ...invite, journalId: 'c'.repeat(64) } })).status, 401);
  assert.equal((await f.send('POST','/api/remote/pair',{ body: invite })).body.synthetic, true);
  assert.equal((await f.send('POST','/api/remote/pair',{ body: invite })).status, 401);
  const replaced = f.invitations.issue(), live = f.invitations.issue();
  assert.equal((await f.send('POST','/api/remote/pair',{ body: replaced })).status, 401);
  f.advance(300000);
  assert.equal((await f.send('POST','/api/remote/pair',{ body: live })).status, 401);
  assert.equal(f.forwarded.length, 0);
});

test('server denies untrusted route, admin bearer, wrong journal and revoked device', async t => {
  const f = await fixture(t);
  const extra = { 'x-axis-journal-id': journalId };
  assert.equal((await raw(f,'POST','/api/host/stop',{ token:admin, body:{}, extra })).status, 403);
  assert.equal((await raw(f,'POST','/api/pair',{ body:{} })).status, 403);
  assert.equal((await f.send('GET','/api/health',{ token:admin })).status, 403);
  assert.equal((await f.send('GET','/api/state',{ token:admin })).status, 403);
  assert.equal((await f.send('GET','/api/state')).status, 401);
  assert.equal((await raw(f,'GET','/api/state',{ token:mobile, extra:{ 'x-axis-journal-id': 'c'.repeat(64) } })).status, 409);
  assert.equal((await raw(f,'GET','/api/state',{ token:mobile, extra:{ ...extra, origin:'https://invalid.test' } })).status, 403);
  assert.equal(f.forwarded.length, 0);
  assert.equal((await f.send('POST','/api/sessions/demo/messages',{ token:mobile, body:{ test:true } })).status, 200);
  assert.equal(f.forwarded.length, 1);
  assert.equal(f.forwarded[0].actor.id, 'synthetic-mobile');
  f.revoke();
  assert.equal((await f.send('POST','/api/actions/demo/decisions',{ token:mobile, body:{ test:true } })).status, 401);
  assert.equal(f.forwarded.length, 1);
});

test('wrong pin, wrong CA or wrong IP SAN never reaches HTTPS request handler', async t => {
  const trusted = certificate(t), other = certificate(t), wrongSan = certificate(t, '127.0.0.2');
  for (const [peer, anchor, pin] of [[trusted, trusted, 'f'.repeat(64)], [other, trusted, certificateFingerprint(other.certificate)], [wrongSan, wrongSan, certificateFingerprint(wrongSan.certificate)]]) {
    let requests = 0;
    const server = https.createServer({ key:peer.key, cert:peer.certificate }, (_req,res) => { requests++; res.end('{}'); });
    const endpoint = await listen(t, server);
    const scope = { endpoint, runtimeId, journalId, tlsFingerprint: pin };
    await assert.rejects(pinnedRemoteRequest(scope, { certificate:anchor.certificate, method:'POST', path:'/api/remote/pair', body:{ synthetic:'secret' }, allowTestLoopback:true }));
    assert.equal(requests, 0);
  }
});

test('redirect is not followed, HTTP URI rejected before request', async t => {
  const cert = certificate(t); let requests = 0;
  const server = https.createServer({ key:cert.key, cert:cert.certificate }, (_req,res) => { requests++; res.writeHead(307, { location:'/api/remote/pair' }); res.end(); });
  const endpoint = await listen(t, server);
  const scope = { endpoint, runtimeId, journalId, tlsFingerprint:certificateFingerprint(cert.certificate) };
  const send = value => pinnedRemoteRequest(value, { certificate:cert.certificate, method:'POST', path:'/api/remote/pair', body:{ synthetic:'secret' }, allowTestLoopback:true });
  await assert.rejects(send(scope), /redirect rejected/);
  assert.equal(requests, 1);
  await assert.rejects(send({ ...scope, endpoint:endpoint.replace('https:', 'http:') }), /request rejected/);
  assert.equal(requests, 1);
});


test('generic remote transport does not advertise or dispatch history, even for authorized fixture actors',async t=>{
  const f=await fixture(t),path='/api/sessions/demo/history?beforeSeq=50&limit=10';
  assert.deepEqual((await f.send('GET','/api/health')).body,{ok:true,transport:'synthetic-remote-tls-v1'});
  assert.equal(remoteRoute('GET',path),null);
  assert.equal(remoteRoute('GET',path,{historyEnabled:'true'}),null);
  assert.equal(remoteRoute('GET',path,{historyEnabled:true}),'approver');
  await assert.rejects(f.send('GET',path,{token:mobile}),/request rejected/);
  assert.equal((await f.send('GET',path,{token:mobile,historyEnabled:true})).status,403);
  assert.equal((await raw(f,'GET',path,{token:mobile,extra:{'x-axis-journal-id':journalId}})).status,403);
  assert.equal(f.forwarded.length,0);
  assert.equal((await f.send('GET','/api/state',{token:mobile})).status,200);
  assert.equal(f.forwarded.length,1);
});
