import test from 'node:test';
import assert from 'node:assert/strict';
import {randomBytes} from 'node:crypto';
import {mkdtempSync, readFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fork, execFileSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {setTimeout as delay} from 'node:timers/promises';
import {pin} from '../services/relay/local_splice.mjs';

const executable = fileURLToPath(new URL('./relay_process_fixture.mjs', import.meta.url));
const id = () => randomBytes(16).toString('hex');
const secret = () => randomBytes(32).toString('hex');

// Generate fixture-only certificates, immediately remove their on-disk copies
// BEFORE child launch. No shared cert directory or inherited environment.
function cert(servername) {
  const dir = mkdtempSync(join(tmpdir(), 'axis-relay-proc-'));
  try {
    const key = join(dir, 'fixture.key'), certificate = join(dir, 'fixture.pem');
    execFileSync('openssl', [
      'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '1',
      '-subj', '/CN=' + servername, '-addext', 'subjectAltName=DNS:' + servername,
      '-addext', 'basicConstraints=critical,CA:FALSE', '-addext',
      'extendedKeyUsage=serverAuth', '-keyout', key, '-out', certificate,
    ], {stdio:'ignore', timeout:5000});
    return {key:readFileSync(key), certificate:readFileSync(certificate), servername};
  } finally { rmSync(dir, {recursive:true, force:true}); }
}
const trust = c => ({certificate:c.certificate, fingerprint:pin(c.certificate), servername:c.servername});

function within(promise, ms = 3500) {
  let timer;
  return Promise.race([
    promise,
    new Promise((_, reject) => { timer = setTimeout(() => reject(Error('subprocess deadline')), ms); }),
  ]).finally(() => clearTimeout(timer));
}

function participant(role, group) {
  const child = fork(executable, [role], {
    env:{}, execArgv:[], serialization:'advanced', stdio:['ignore', 'ignore', 'ignore', 'ipc'],
  });
  let serial = 0, stopped = false;
  const awaiting = new Map();
  let exit;
  const exited = new Promise(resolve => { exit = resolve; });
  child.on('message', msg => {
    const waiter = awaiting.get(msg.rid);
    if (!waiter) return;
    awaiting.delete(msg.rid);
    if (msg.ok === true) waiter.resolve(msg.value);
    else waiter.reject(Error(role + ' denied fixture request'));
  });
  function finish() {
    stopped = true;
    for (const waiter of awaiting.values()) waiter.reject(Error(role + ' exited'));
    awaiting.clear();
    exit();
  }
  child.once('exit', finish);
  child.once('error', finish);
  const rpc = (command, config) => {
    if (stopped) return Promise.reject(Error(role + ' exited'));
    const rid = ++serial;
    return within(new Promise((resolve, reject) => {
      awaiting.set(rid, {resolve, reject});
      child.send({rid, command, ...(config ? {config} : {})}, err => {
        if (err && awaiting.delete(rid)) reject(Error(role + ' IPC failed'));
      });
    })).finally(() => awaiting.delete(rid));
  };
  const result = {
    child, rpc,
    async kill() {
      if (!stopped) child.kill('SIGKILL');
      await within(exited, 2000);
    },
    async close() {
      if (stopped) return;
      if (child.connected) child.disconnect();
      try { await within(exited, 1800); }
      catch { await result.kill(); }
    },
  };
  group.push(result);
  return result;
}

async function waitFor(check, ms = 2200) {
  const end = Date.now() + ms;
  do {
    const value = await check();
    if (value) return value;
    await delay(20);
  } while (Date.now() < end);
  throw Error('fixture condition timed out');
}

function fixture(t) {
  const all = [], relayCert = cert('relay-process.test'), hostCert = cert('host-process.test');
  const hostId = id(), hostSecret = secret();
  t.after(async () => { await Promise.all(all.map(p => p.close())); });
  const make = role => participant(role, all);
  async function relay() {
    const process = make('relay');
    const ready = await process.rpc('init', {
      key:relayCert.key, certificate:relayCert.certificate, hostId, hostSecret,
    });
    return {process, ...ready};
  }
  async function host(r, overrides = {}) {
    const process = make('host');
    const ready = await process.rpc('init', {
      key:hostCert.key, certificate:hostCert.certificate, relayPort:r.hostPort,
      relayTrust:trust(relayCert), hostId, hostSecret, replyMode:'reply', ...overrides,
    });
    return {process, ...ready};
  }
  async function phone(r, overrides = {}) {
    const process = make('phone');
    const ready = await process.rpc('init', {
      relayPort:r.phonePort, hostId, hostTrust:trust(hostCert), ...overrides,
    });
    return {process, ...ready};
  }
  return {relay, host, phone, hostTrust:trust(hostCert), wrongTrust:trust(relayCert)};
}
const state = role => role.process.rpc('status');

async function proveExchange(r,h,p) {
  assert.equal(new Set([r.pid,h.pid,p.pid,process.pid]).size, 4);
  const proof = await p.process.rpc('send');
  assert.equal(proof.replyVerified, true);
  assert.match(proof.requestDigest, /^[a-f0-9]{64}$/);
  const hostState = await state(h);
  assert.equal(hostState.messages, 1);
  assert.equal(hostState.lastDigest, proof.requestDigest);
  const relayState = await state(r);
  assert.ok(relayState.opaqueBytes > 0);
  assert.equal(relayState.streams, 1);
}

test('three distinct child processes: private TLS key placement, pinned inner request/reply without plaintext IPC', {timeout:15000}, async t => {
  const f = fixture(t), r = await f.relay(), h = await f.host(r), p = await f.phone(r);
  await proveExchange(r,h,p);
  assert.equal((await state(p)).sends, 1);
  await assert.rejects(p.process.rpc('send'));
  assert.equal((await state(h)).messages, 1);
});

test('separate processes reject foreign route, host registration secret, wrong inner trust and pin', {timeout:15000}, async t => {
  const f = fixture(t), r = await f.relay(), h = await f.host(r);
  await assert.rejects(f.phone(r, {hostId:id()}), /denied fixture request/);
  await assert.rejects(f.host(r, {hostSecret:secret()}), /denied fixture request/);
  await assert.rejects(f.phone(r, {hostTrust:f.wrongTrust}), /denied fixture request/);
  await assert.rejects(f.phone(r, {hostTrust:{...f.hostTrust, fingerprint:'f'.repeat(64)}}), /denied fixture request/);
  await waitFor(async () => (await state(r)).streams === 0);
  assert.equal((await state(h)).messages, 0);
  const p = await f.phone(r);
  await proveExchange(r,h,p);
});

test('kill relay process: inner stream closes, old host/phone do not reconnect or replay on new relay', {timeout:15000}, async t => {
  const f = fixture(t), r = await f.relay(), h = await f.host(r), p = await f.phone(r);
  await proveExchange(r,h,p);
  await r.process.kill();
  await waitFor(async () => (await state(p)).closed);
  await waitFor(async () => (await state(h)).connections === 0);
  const second = await f.relay();
  assert.equal((await state(second)).registered, 0);
  assert.deepEqual(await state(p), {closed:true,sends:1});
  await assert.rejects(p.process.rpc('send'));
  assert.equal((await state(h)).messages, 1);
  await h.process.close();
  const h2 = await f.host(second);
  await delay(100);
  assert.equal((await state(h2)).messages, 0);
  assert.equal((await state(second)).streams, 0);
  const p2 = await f.phone(second);
  await proveExchange(second,h2,p2);
  assert.equal((await state(p)).sends, 1);
});

test('kill host process: relay removes registration, phone fails closed, explicit new registration has no replay', {timeout:15000}, async t => {
  const f = fixture(t), r = await f.relay(), h = await f.host(r), p = await f.phone(r);
  await proveExchange(r,h,p);
  await h.process.kill();
  await waitFor(async () => (await state(p)).closed);
  await waitFor(async () => {
    const s = await state(r);
    return s.registered === 0 && s.streams === 0 && s.pending === 0;
  });
  await assert.rejects(f.phone(r), /denied fixture request/);
  const h2 = await f.host(r);
  await delay(100);
  assert.equal((await state(h2)).messages, 0);
  assert.deepEqual(await state(p), {closed:true,sends:1});
  await assert.rejects(p.process.rpc('send'));
  const p2 = await f.phone(r);
  await proveExchange(r,h2,p2);
  assert.equal((await state(p)).sends, 1);
});

test('lost reply: host received one request before kill, old phone never resends after explicit replacement', {timeout:15000}, async t => {
  const f = fixture(t), r = await f.relay(), h = await f.host(r, {replyMode:'hold'}), p = await f.phone(r);
  const pending = p.process.rpc('send');
  // Attach the rejection expectation before the intentional fault.
  const rejected = assert.rejects(pending, /denied fixture request/);
  await waitFor(async () => (await state(h)).messages === 1);
  assert.equal((await state(p)).sends, 1);
  await h.process.kill(); // host accepted bytes but withheld response
  await rejected;
  await waitFor(async () => (await state(p)).closed);
  await waitFor(async () => (await state(r)).registered === 0);
  const h2 = await f.host(r);
  await delay(200);
  assert.equal((await state(h2)).messages, 0);
  assert.deepEqual(await state(p), {closed:true,sends:1});
  await assert.rejects(p.process.rpc('send'));
  const p2 = await f.phone(r);
  await proveExchange(r,h2,p2);
});
