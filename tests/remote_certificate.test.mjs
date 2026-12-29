import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import https from 'node:https';
import { createHash, createPrivateKey, X509Certificate } from 'node:crypto';
import { once } from 'node:events';
import { execFileSync, spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { loadOrCreateRemoteCertificate } from '../services/host/remote_certificate.mjs';
import { pinnedRemoteRequest } from '../services/host/remote_transport.mjs';

const DAY = 24 * 60 * 60 * 1000;
const HOST = '192.168.4.7';
const DIR = 'remote-tls-v1';
const files = ['certificate.pem', 'key.pem', 'manifest.json'];
const certModule = new URL('../services/host/remote_certificate.mjs', import.meta.url).href;
const privateRuntime = t => {
  const runtime = fs.mkdtempSync(path.join(os.tmpdir(), 'axis-synthetic-remote-cert-'));
  t.after(() => fs.rmSync(runtime, { recursive: true, force: true }));
  return runtime;
};
const generate = (t, host = HOST, extra = {}) => {
  const runtime = privateRuntime(t);
  const material = loadOrCreateRemoteCertificate({ runtime, host, ...extra });
  return { runtime, dir: path.join(runtime, DIR), ...material };
};
const refused = fn => assert.throws(fn, e =>
  /^REMOTE_CERTIFICATE_(?:INVALID(?:_HOST)?|STORAGE_DENIED|CLOCK_DENIED)$/.test(e?.code) &&
  e.message === 'Remote certificate material unavailable');
const hash = b => createHash('sha256').update(b).digest('hex');
function snapshot(dir) {
  return Object.fromEntries(fs.readdirSync(dir).sort().map(name => [name, hash(fs.readFileSync(path.join(dir, name)))]));
}

test('built-in EC P-256 private-IP leaf, exact pin, restrictive files and stable reload', t => {
  const now = Date.now(), f = generate(t, HOST, { clock: () => now });
  const cert = new X509Certificate(f.certificate);
  const key = createPrivateKey(f.key);
  assert.equal(key.asymmetricKeyType, 'ec');
  assert.equal(key.asymmetricKeyDetails.namedCurve, 'prime256v1');
  assert.equal(cert.ca, false);
  assert.equal(cert.subject, cert.issuer);
  assert.equal(cert.checkIP(HOST), HOST);
  assert.equal(cert.checkIP('192.168.4.8'), undefined);
  assert.equal(cert.checkHost('Axis Remote TLS v1', { subject: 'never' }), undefined);
  assert.equal(cert.subjectAltName, 'IP Address:' + HOST);
  assert.deepEqual(cert.keyUsage, ['1.3.6.1.5.5.7.3.1']);
  assert.ok(cert.verify(cert.publicKey) && cert.checkPrivateKey(key));
  assert.equal(Date.parse(cert.validTo) - Date.parse(cert.validFrom), 90 * DAY);
  assert.ok(Date.parse(cert.validFrom) <= now && now < Date.parse(cert.validTo));
  assert.equal(f.tlsFingerprint, hash(cert.raw));
  assert.equal(fs.statSync(f.dir).mode & 0o7777, 0o700);
  assert.deepEqual(fs.readdirSync(f.dir).sort(), files);
  for (const filename of files) {
    const info = fs.lstatSync(path.join(f.dir, filename));
    assert.ok(info.isFile()); assert.equal(info.mode & 0o7777, 0o600);
    assert.equal(info.nlink, 1); assert.equal(info.uid, process.getuid());
  }
  assert.deepEqual(JSON.parse(fs.readFileSync(path.join(f.dir, 'manifest.json'))),
    { version: 1, host: HOST, tlsFingerprint: f.tlsFingerprint });
  const before = snapshot(f.dir);
  const again = loadOrCreateRemoteCertificate({ runtime: f.runtime, host: HOST, clock: () => now + DAY });
  assert.ok(again.key.equals(f.key) && again.certificate.equals(f.certificate));
  assert.equal(again.tlsFingerprint, f.tlsFingerprint);
  assert.deepEqual(snapshot(f.dir), before);
});

test('actual loopback TLS trust uses generated leaf and exact SHA256 pin', async t => {
  const f = generate(t, '127.0.0.1', { allowTestLoopback: true });
  let requests = 0;
  const server = https.createServer({ key: f.key, cert: f.certificate, minVersion: 'TLSv1.2' }, (_req, res) => {
    requests++;
    res.writeHead(200, { 'content-type': 'application/json', connection: 'close' });
    res.end('{"synthetic":true}');
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => new Promise(resolve => server.close(resolve)));
  const scope = { endpoint: `https://127.0.0.1:${server.address().port}`,
    runtimeId: 'a'.repeat(64), journalId: 'b'.repeat(64), tlsFingerprint: f.tlsFingerprint };
  const request = s => pinnedRemoteRequest(s, {
    certificate: f.certificate, method: 'GET', path: '/api/remote/identity', allowTestLoopback: true,
  });
  assert.equal((await request(scope)).status, 200);
  assert.equal(requests, 1);
  const wrongPin = (f.tlsFingerprint[0] === 'f' ? 'e' : 'f') + f.tlsFingerprint.slice(1);
  await assert.rejects(request({ ...scope, tlsFingerprint: wrongPin }));
  assert.equal(requests, 1, 'wrong pin emitted no HTTP');
});

test('canonical RFC1918 host only; invalid address/clock creates no material', t => {
  const runtime = privateRuntime(t);
  for (const host of ['127.0.0.1', '127.0.0.2', '8.8.8.8', '0.0.0.0', '169.254.1.2',
    '192.168.04.7', '192.168.4.256', '192.168.4.7\n', '192.168.4.7:8789',
    'https://192.168.4.7', 'localhost', '[::1]', '172.15.2.3', '172.32.2.3', null]) {
    refused(() => loadOrCreateRemoteCertificate({ runtime, host }));
    assert.deepEqual(fs.readdirSync(runtime), []);
  }
  refused(() => loadOrCreateRemoteCertificate({ runtime, host: '127.0.0.2', allowTestLoopback: true }));
  refused(() => loadOrCreateRemoteCertificate({ runtime, host: HOST, clock: () => NaN }));
  assert.deepEqual(fs.readdirSync(runtime), []);
  for (const host of ['10.1.2.3', '172.16.0.1', '172.31.9.9']) {
    const f = generate(t, host);
    assert.equal(new X509Certificate(f.certificate).checkIP(host), host);
  }
});

test('expired, different-host and future certificates remain intact and fail closed', t => {
  const now = Date.now(), f = generate(t, HOST, { clock: () => now });
  const before = snapshot(f.dir);
  for (const options of [
    { host: '192.168.4.8', clock: () => now },
    { host: HOST, clock: () => now + 91 * DAY },
    { host: HOST, clock: () => now - DAY },
  ]) {
    refused(() => loadOrCreateRemoteCertificate({ runtime: f.runtime, ...options }));
    assert.deepEqual(snapshot(f.dir), before);
  }
  let calls = 0;
  refused(() => loadOrCreateRemoteCertificate({ runtime: f.runtime, host: HOST,
    clock: () => calls++ === 0 ? now : now - 1 }));
  assert.deepEqual(snapshot(f.dir), before);
});

test('present partial/orphan/extra directories do not regenerate or repair', t => {
  for (const mode of ['empty', 'missing-manifest', 'orphan-stage', 'extra', 'empty-key']) {
    if (mode === 'empty') {
      const runtime = privateRuntime(t);
      fs.mkdirSync(path.join(runtime, DIR), { mode: 0o700 });
      refused(() => loadOrCreateRemoteCertificate({ runtime, host: HOST }));
      assert.deepEqual(fs.readdirSync(path.join(runtime, DIR)), []);
      continue;
    }
    const f = generate(t);
    if (mode === 'missing-manifest') fs.unlinkSync(path.join(f.dir, 'manifest.json'));
    if (mode === 'orphan-stage') fs.writeFileSync(path.join(f.dir, 'key.pem.stage'), 'synthetic', { mode: 0o600 });
    if (mode === 'extra') fs.writeFileSync(path.join(f.dir, 'extra'), '', { mode: 0o600 });
    if (mode === 'empty-key') fs.writeFileSync(path.join(f.dir, 'key.pem'), '');
    const before = snapshot(f.dir);
    refused(() => loadOrCreateRemoteCertificate({ runtime: f.runtime, host: HOST }));
    assert.deepEqual(snapshot(f.dir), before);
  }
});

test('unsafe runtime/dir/file permissions, symlink, hardlink and special file denied', t => {
  const insecure = privateRuntime(t);
  fs.chmodSync(insecure, 0o755);
  refused(() => loadOrCreateRemoteCertificate({ runtime: insecure, host: HOST }));
  assert.deepEqual(fs.readdirSync(insecure), []);
  const target = generate(t);
  const symlinkParent = privateRuntime(t);
  const runtimeSymlink = path.join(symlinkParent, 'runtime-link');
  fs.symlinkSync(target.runtime, runtimeSymlink);
  refused(() => loadOrCreateRemoteCertificate({ runtime: runtimeSymlink, host: HOST }));
  const dirSymlink = privateRuntime(t);
  fs.symlinkSync(target.dir, path.join(dirSymlink, DIR));
  refused(() => loadOrCreateRemoteCertificate({ runtime: dirSymlink, host: HOST }));
  for (const kind of ['dir-mode', 'file-mode', 'key-symlink', 'key-hardlink', 'key-directory']) {
    const f = generate(t), key = path.join(f.dir, 'key.pem');
    if (kind === 'dir-mode') fs.chmodSync(f.dir, 0o755);
    if (kind === 'file-mode') fs.chmodSync(key, 0o644);
    if (kind === 'key-symlink') {
      fs.unlinkSync(key);
      fs.symlinkSync(path.join(target.dir, 'key.pem'), key);
    }
    if (kind === 'key-hardlink') fs.linkSync(key, path.join(f.runtime, 'alias.pem'));
    if (kind === 'key-directory') {
      fs.unlinkSync(key); fs.mkdirSync(key, { mode: 0o700 });
    }
    refused(() => loadOrCreateRemoteCertificate({ runtime: f.runtime, host: HOST }));
    if (kind === 'file-mode') assert.equal(fs.statSync(key).mode & 0o777, 0o644);
    if (kind === 'key-symlink') assert.ok(fs.lstatSync(key).isSymbolicLink());
    if (kind === 'key-hardlink') assert.equal(fs.statSync(key).nlink, 2);
  }
  assert.equal(loadOrCreateRemoteCertificate({ runtime: target.runtime, host: HOST }).tlsFingerprint, target.tlsFingerprint);
});

test('key/certificate/manifest replacement, malformed or oversized bytes denied without rewrite', t => {
  const other = generate(t);
  for (const kind of ['key', 'cert', 'pair', 'manifest', 'trailing-cert', 'oversized-key', 'bad-signature']) {
    const f = generate(t), key = path.join(f.dir, 'key.pem'), cert = path.join(f.dir, 'certificate.pem');
    if (['key', 'pair'].includes(kind)) fs.writeFileSync(key, other.key);
    if (['cert', 'pair'].includes(kind)) fs.writeFileSync(cert, other.certificate);
    if (kind === 'manifest') fs.writeFileSync(path.join(f.dir, 'manifest.json'),
      JSON.stringify({ version: 1, host: HOST, tlsFingerprint: other.tlsFingerprint }) + '\n');
    if (kind === 'trailing-cert') fs.appendFileSync(cert, '\n');
    if (kind === 'oversized-key') fs.writeFileSync(key, Buffer.alloc(4097, 65));
    if (kind === 'bad-signature') {
      const raw = Buffer.from(new X509Certificate(f.certificate).raw);
      raw[raw.length - 1] ^= 1;
      fs.writeFileSync(cert, '-----BEGIN CERTIFICATE-----\n' + raw.toString('base64').match(/.{1,64}/g).join('\n') + '\n-----END CERTIFICATE-----\n');
    }
    const before = snapshot(f.dir);
    refused(() => loadOrCreateRemoteCertificate({ runtime: f.runtime, host: HOST }));
    assert.deepEqual(snapshot(f.dir), before);
  }
});

test('exclusive publication under concurrent synthetic creators yields one enrolled identity', async t => {
  const runtime = privateRuntime(t);
  const worker = `import {loadOrCreateRemoteCertificate as load} from ${JSON.stringify(certModule)};
try { const f=load({runtime:process.argv[1],host:${JSON.stringify(HOST)}}); process.stdout.write(f.tlsFingerprint); }
catch(e){ process.stdout.write(e.code??"UNKNOWN"); process.exitCode=1; }`;
  const results = await Promise.all(Array.from({ length: 5 }, async () => {
    const child = spawn(process.execPath, ['--input-type=module', '-e', worker, runtime], { stdio: ['ignore', 'pipe', 'ignore'] });
    let output = '';
    child.stdout.on('data', chunk => { output += chunk; });
    const [code] = await once(child, 'close');
    return { code, output };
  }));
  const success = results.filter(r => r.code === 0);
  assert.ok(success.length >= 1);
  const final = loadOrCreateRemoteCertificate({ runtime, host: HOST });
  assert.ok(success.every(r => r.output === final.tlsFingerprint));
  assert.ok(results.filter(r => r.code !== 0).every(r =>
    /^REMOTE_CERTIFICATE_(INVALID|STORAGE_DENIED)$/.test(r.output)));
  const dir = path.join(runtime, DIR);
  assert.deepEqual(fs.readdirSync(dir).sort(), files);
  assert.ok(files.every(name => fs.lstatSync(path.join(dir, name)).nlink === 1));
});

test('generated EC leaf is accepted by actual Apple native pinned SecTrust transport',
  { timeout: 30000, skip: process.platform !== 'darwin' && 'Apple Security runtime requires macOS' }, async t => {
    const f = generate(t, '127.0.0.1', { allowTestLoopback: true });
    const build = privateRuntime(t), probe = path.join(build, 'native-probe');
    // Compile only the existing isolated native transport and synthetic probe.
    // No app/signing, simulator, device or production listener.
    execFileSync('swiftc', ['-parse-as-library', '-module-cache-path', path.join(build, 'cache'),
      fileURLToPath(new URL('../apps/axis_client/ios/Runner/AxisPinnedRemoteTransport.swift', import.meta.url)),
      fileURLToPath(new URL('./native-remote-transport-probe.swift', import.meta.url)), '-o', probe],
      { stdio: 'ignore' });
    let scope, requests = [];
    const server = https.createServer({ key: f.key, cert: f.certificate, minVersion: 'TLSv1.2' }, (req, res) => {
      requests.push({ path: req.url, bearer: req.headers.authorization !== undefined });
      res.writeHead(200, { 'content-type': 'application/json', connection: 'close' });
      res.end(JSON.stringify({ runtimeId: scope.runtimeId, journalId: scope.journalId,
        tlsFingerprint: scope.tlsFingerprint }));
    });
    server.listen(0, '127.0.0.1');
    await once(server, 'listening');
    t.after(() => new Promise(resolve => server.close(resolve)));
    scope = { endpoint: `https://127.0.0.1:${server.address().port}`,
      runtimeId: 'a'.repeat(64), journalId: 'b'.repeat(64), tlsFingerprint: f.tlsFingerprint };
    const config = path.join(build, 'probe-config.json');
    fs.writeFileSync(config, JSON.stringify({ mode: 'route', scope, token: 'A'.repeat(43) }), { mode: 0o600 });
    const child = spawn(probe, [config], { stdio: ['ignore', 'pipe', 'ignore'] });
    let output = '';
    child.stdout.on('data', chunk => { output += chunk; });
    const timer = setTimeout(() => child.kill('SIGKILL'), 15000);
    try {
      const [code] = await once(child, 'close');
      assert.equal(code, 0, 'generated leaf native fixture failed');
      assert.match(output, /PASS native transport fixture/);
      assert.deepEqual(requests, [{ path: '/api/remote/identity', bearer: false }]);
    } finally { clearTimeout(timer); }
  });
