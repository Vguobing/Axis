// Remote host TLS material, separate from listener or invitation activation.
// Caller must own the authoritative runtime lock. Files are private owner
// storage; a same-UID attacker who replaces *all* material incl. manifest
// cannot be independently distinguished here, but old devices retain their
// exact certificate pin and server-side enrollment scope. No auto rotation.
import fs from 'node:fs';
import path from 'node:path';
import {
  createHash, createPrivateKey, createPublicKey, generateKeyPairSync,
  randomBytes, sign, X509Certificate,
} from 'node:crypto';
import { validateRemoteEndpoint } from './remote_pairing.mjs';

const DIR = 'remote-tls-v1';
const KEY = 'key.pem';
const CERT = 'certificate.pem';
const MANIFEST = 'manifest.json';
const FILES = [CERT, KEY, MANIFEST].sort();
const MAX_KEY = 4096, MAX_CERT = 8192, MAX_MANIFEST = 512;
const DAY = 24 * 60 * 60 * 1000;
const LIFETIME = 90 * DAY;
const BACKDATE = 5 * 60 * 1000;

class RemoteCertificateError extends Error {
  constructor(code) {
    // Never disclose filesystem paths, certificate content, keys or system
    // exception text. These codes are safe to surface to local operator.
    super('Remote certificate material unavailable');
    this.code = code;
  }
}
const fail = code => { throw new RemoteCertificateError(code); };
const invalid = () => fail('REMOTE_CERTIFICATE_INVALID');
const denied = () => fail('REMOTE_CERTIFICATE_STORAGE_DENIED');
const hex = /^[0-9a-f]{64}$/;

function hostBytes(host, allowTestLoopback) {
  if (typeof host !== 'string' ||
      !validateRemoteEndpoint(`https://${host}:1024`, { allowTestLoopback: allowTestLoopback === true })) {
    fail('REMOTE_CERTIFICATE_INVALID_HOST');
  }
  return Buffer.from(host.split('.').map(Number));
}

function nowMillis(clock) {
  const value = clock();
  if (!Number.isSafeInteger(value) || value < BACKDATE + 1000 || value > 253402300799000 - LIFETIME) {
    fail('REMOTE_CERTIFICATE_CLOCK_DENIED');
  }
  return value;
}

// Narrow DER encoder for an RFC 5280 v3 self-signed TLS leaf. No external
// binaries, shell, arbitrary OID parser or caller-supplied extensions.
function der(tag, ...parts) {
  const value = Buffer.concat(parts);
  const n = value.length;
  if (n < 128) return Buffer.concat([Buffer.from([tag, n]), value]);
  const bytes = [];
  for (let remaining = n; remaining > 0; remaining = Math.floor(remaining / 256)) bytes.unshift(remaining % 256);
  if (bytes.length > 3) invalid();
  return Buffer.concat([Buffer.from([tag, 0x80 | bytes.length, ...bytes]), value]);
}
const seq = (...parts) => der(0x30, ...parts);
const oid = (...bytes) => der(0x06, Buffer.from(bytes));
const version = der(0xa0, der(0x02, Buffer.from([2])));
const algorithm = seq(oid(0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02)); // ecdsa-with-SHA256
const name = seq(der(0x31, seq(oid(0x55, 0x04, 0x03), der(0x0c, Buffer.from('Axis Remote TLS v1')))));
const critical = der(0x01, Buffer.from([0xff]));
function extensions(ip) {
  return der(0xa3, seq(
    // CA:false is the DER-omitted DEFAULT; no CA or cert-sign permission.
    seq(oid(0x55, 0x1d, 0x13), critical, der(0x04, seq())),
    // KeyUsage digitalSignature only (bit 0, seven unused bits).
    seq(oid(0x55, 0x1d, 0x0f), critical, der(0x04, der(0x03, Buffer.from([7, 0x80])))),
    // ExtendedKeyUsage id-kp-serverAuth, explicit, no anyExtendedKeyUsage.
    seq(oid(0x55, 0x1d, 0x25), der(0x04, seq(oid(0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01)))),
    // Sole SAN is a four-byte iPAddress, never a textual dNSName or CN.
    seq(oid(0x55, 0x1d, 0x11), der(0x04, seq(der(0x87, ip)))),
  ));
}
function serial() {
  const bytes = randomBytes(16);
  // Positive, canonical, nonzero 128-bit-width random serial.
  bytes[0] = (bytes[0] & 0x7f) || 1;
  return der(0x02, bytes);
}
const pad = (value, width = 2) => String(value).padStart(width, '0');
function time(millis) {
  const date = new Date(millis), year = date.getUTCFullYear();
  const rest = pad(date.getUTCMonth() + 1) + pad(date.getUTCDate()) +
    pad(date.getUTCHours()) + pad(date.getUTCMinutes()) + pad(date.getUTCSeconds()) + 'Z';
  if (year >= 1950 && year <= 2049) return der(0x17, Buffer.from(pad(year % 100) + rest));
  return der(0x18, Buffer.from(pad(year, 4) + rest));
}
function pem(label, bytes) {
  const body = bytes.toString('base64').match(/.{1,64}/g)?.join('\n');
  if (!body) invalid();
  return Buffer.from(`-----BEGIN ${label}-----\n${body}\n-----END ${label}-----\n`);
}
function generate(ip, now) {
  const { privateKey, publicKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const key = Buffer.from(privateKey.export({ type: 'pkcs8', format: 'pem' }));
  const spki = publicKey.export({ type: 'spki', format: 'der' });
  const start = Math.floor((now - BACKDATE) / 1000) * 1000;
  const tbs = seq(version, serial(), algorithm, name, seq(time(start), time(start + LIFETIME)),
    name, spki, extensions(ip));
  const signature = sign('sha256', tbs, { key: privateKey, dsaEncoding: 'der' });
  const certificate = pem('CERTIFICATE', seq(tbs, algorithm, der(0x03, Buffer.from([0]), signature)));
  return { key, certificate };
}

// Bounded canonical DER reader. Verify the exact generated v1 profile, not
// a permissive generic certificate parser. Node/OpenSSL still performs the
// actual X509 signature, key and IP checks in addition to the schema checks.
class Reader {
  constructor(bytes, offset = 0, end = bytes.length) { this.bytes = bytes; this.offset = offset; this.end = end; }
  byte() { if (this.offset >= this.end) invalid(); return this.bytes[this.offset++]; }
  read(expected) {
    const start = this.offset, tag = this.byte();
    if ((tag & 31) === 31 || (expected !== undefined && tag !== expected)) invalid();
    let len = this.byte();
    if (len >= 128) {
      const count = len & 127;
      if (count < 1 || count > 3) invalid();
      len = this.byte();
      if (len === 0) invalid();
      for (let i = 1; i < count; i++) len = len * 256 + this.byte();
      if (len < 128) invalid();
    }
    const valueStart = this.offset, end = valueStart + len;
    if (end > this.end) invalid();
    this.offset = end;
    return { raw: this.bytes.subarray(start, end), value: this.bytes.subarray(valueStart, end),
      tag, reader: () => new Reader(this.bytes, valueStart, end) };
  }
  done() { if (this.offset !== this.end) invalid(); }
}
function same(actual, required) { if (!actual.equals(required)) invalid(); }
function parseTime(value) {
  const short = value.tag === 0x17;
  if (!(short || value.tag === 0x18)) invalid();
  const text = value.value.toString('ascii');
  // toString('ascii') strips bit 7; require exact ASCII.
  if (!value.value.equals(Buffer.from(text, 'ascii')) || !new RegExp(`^[0-9]{${short ? 12 : 14}}Z$`).test(text) ||
      text.length !== (short ? 13 : 15)) invalid();
  const digits = short ? 2 : 4;
  let year = Number(text.slice(0, digits));
  if (short) year += year >= 50 ? 1900 : 2000;
  if (!short && year >= 1950 && year <= 2049) invalid();
  const [month, day, hour, minute, second] = Array.from({ length: 5 }, (_, i) => Number(text.slice(digits + 2 * i, digits + 2 * i + 2)));
  const date = new Date(0);
  date.setUTCFullYear(year, month - 1, day);
  date.setUTCHours(hour, minute, second, 0);
  const result = date.getTime();
  if (!Number.isFinite(result)) invalid();
  same(time(result), value.raw); // rejects impossible dates/normalization
  return result;
}
function verify(key, certificate, ip, host, now) {
  try {
    if (!Buffer.isBuffer(key) || !Buffer.isBuffer(certificate) ||
        !key.length || key.length > MAX_KEY || !certificate.length || certificate.length > MAX_CERT) invalid();
    const privateKey = createPrivateKey({ key, format: 'pem', type: 'pkcs8' });
    if (privateKey.asymmetricKeyType !== 'ec' ||
        privateKey.asymmetricKeyDetails?.namedCurve !== 'prime256v1') invalid();
    same(Buffer.from(privateKey.export({ type: 'pkcs8', format: 'pem' })), key);
    const spki = createPublicKey(privateKey).export({ type: 'spki', format: 'der' });
    const cert = new X509Certificate(certificate);
    same(pem('CERTIFICATE', cert.raw), certificate); // no extra PEM/chain/trailing bytes
    const fingerprint = createHash('sha256').update(cert.raw).digest('hex');
    if (!hex.test(fingerprint) || cert.ca || cert.checkIP(host) !== host ||
        !cert.checkPrivateKey(privateKey) || !cert.verify(cert.publicKey)) invalid();
    same(cert.publicKey.export({ type: 'spki', format: 'der' }), spki);
    const root = new Reader(cert.raw), outer = root.read(0x30).reader();
    root.done();
    const tbs = outer.read(0x30).reader();
    same(outer.read(0x30).raw, algorithm);
    const sig = outer.read(0x03).value;
    if (sig.length < 2 || sig[0] !== 0) invalid();
    outer.done();
    same(tbs.read(0xa0).raw, version);
    const sn = tbs.read(0x02).value;
    if (sn.length !== 16 || sn[0] === 0 || sn[0] >= 128) invalid();
    same(tbs.read(0x30).raw, algorithm);
    same(tbs.read(0x30).raw, name);
    const validity = tbs.read(0x30).reader();
    const start = parseTime(validity.read()), end = parseTime(validity.read());
    validity.done();
    if (end - start !== LIFETIME || start > now || now >= end ||
        start !== Date.parse(cert.validFrom) || end !== Date.parse(cert.validTo)) invalid();
    same(tbs.read(0x30).raw, name);
    same(tbs.read(0x30).raw, spki);
    same(tbs.read(0xa3).raw, extensions(ip));
    tbs.done();
    return fingerprint;
  } catch (error) {
    if (error instanceof RemoteCertificateError) throw error;
    invalid();
  }
}

function manifest(host, fingerprint) {
  return Buffer.from(JSON.stringify({ version: 1, host, tlsFingerprint: fingerprint }) + '\n');
}
function sameObject(a, b) { return a.dev === b.dev && a.ino === b.ino; }
function owner(info) { return typeof process.getuid === 'function' && info.uid === BigInt(process.getuid()); }
function directoryInfo(info) {
  if (!info.isDirectory() || info.isSymbolicLink() || !owner(info) || (info.mode & 0o7777n) !== 0o700n) denied();
}
function fileInfo(info, max) {
  if (!info.isFile() || info.isSymbolicLink() || !owner(info) || info.nlink !== 1n ||
      (info.mode & 0o7777n) !== 0o600n || info.size < 1n || info.size > BigInt(max)) denied();
}
const flags = fs.constants;
function openDirectory(dir) {
  const observed = fs.lstatSync(dir, { bigint: true });
  directoryInfo(observed);
  const fd = fs.openSync(dir, flags.O_RDONLY | flags.O_DIRECTORY | flags.O_NOFOLLOW);
  try {
    const info = fs.fstatSync(fd, { bigint: true });
    directoryInfo(info);
    if (!sameObject(observed, info)) denied();
    return { fd, dir, info };
  } catch (error) { fs.closeSync(fd); throw error; }
}
function checkDirectory(handle) {
  const actual = fs.lstatSync(handle.dir, { bigint: true });
  const held = fs.fstatSync(handle.fd, { bigint: true });
  directoryInfo(actual); directoryInfo(held);
  if (!sameObject(actual, handle.info) || !sameObject(held, handle.info)) denied();
}
function readFile(dir, filename, max) {
  checkDirectory(dir);
  const location = path.join(dir.dir, filename);
  const observed = fs.lstatSync(location, { bigint: true });
  fileInfo(observed, max);
  const fd = fs.openSync(location, flags.O_RDONLY | flags.O_NOFOLLOW | flags.O_NONBLOCK);
  try {
    const info = fs.fstatSync(fd, { bigint: true });
    fileInfo(info, max);
    if (!sameObject(info, observed)) denied();
    const bytes = Buffer.alloc(max + 1);
    let offset = 0;
    while (offset < bytes.length) {
      const n = fs.readSync(fd, bytes, offset, bytes.length - offset, null);
      if (n === 0) break;
      offset += n;
    }
    const final = fs.fstatSync(fd, { bigint: true });
    const current = fs.lstatSync(location, { bigint: true });
    fileInfo(final, max); fileInfo(current, max);
    if (offset > max || BigInt(offset) !== info.size || final.size !== info.size ||
        final.mtimeNs !== info.mtimeNs || final.ctimeNs !== info.ctimeNs ||
        !sameObject(final, info) || !sameObject(final, current) ||
        current.mtimeNs !== final.mtimeNs || current.ctimeNs !== final.ctimeNs) denied();
    checkDirectory(dir);
    return bytes.subarray(0, offset);
  } finally { fs.closeSync(fd); }
}

// File is fsynced before a no-overwrite publication. The link is transient;
// remove stage immediately. Crash/orphan, extra file or multiple links make
// the entire already-reserved directory invalid; no cleanup/regeneration.
function publish(dir, filename, value, max) {
  checkDirectory(dir);
  const stage = path.join(dir.dir, filename + '.stage');
  const final = path.join(dir.dir, filename);
  const fd = fs.openSync(stage, flags.O_WRONLY | flags.O_CREAT | flags.O_EXCL | flags.O_NOFOLLOW, 0o600);
  try {
    fs.writeFileSync(fd, value);
    fs.fsyncSync(fd);
    const info = fs.fstatSync(fd, { bigint: true });
    fileInfo(info, max);
    if (info.size !== BigInt(value.length)) denied();
    checkDirectory(dir);
    fs.linkSync(stage, final); // atomic exclusive publish; EEXIST fails
    const staged = fs.lstatSync(stage, { bigint: true }), linked = fs.lstatSync(final, { bigint: true });
    if (!sameObject(staged, info) || !sameObject(linked, info) || staged.nlink !== 2n || linked.nlink !== 2n) denied();
    fs.unlinkSync(stage);
    const published = fs.lstatSync(final, { bigint: true });
    fileInfo(published, max);
    if (!sameObject(published, info)) denied();
    fs.fsyncSync(dir.fd);
  } finally { fs.closeSync(fd); }
}

function load(dir, host, ip, now) {
  checkDirectory(dir);
  if (JSON.stringify(fs.readdirSync(dir.dir).sort()) !== JSON.stringify(FILES)) invalid();
  const key = readFile(dir, KEY, MAX_KEY);
  const certificate = readFile(dir, CERT, MAX_CERT);
  const expected = readFile(dir, MANIFEST, MAX_MANIFEST);
  const tlsFingerprint = verify(key, certificate, ip, host, now);
  same(expected, manifest(host, tlsFingerprint));
  if (JSON.stringify(fs.readdirSync(dir.dir).sort()) !== JSON.stringify(FILES)) invalid();
  checkDirectory(dir);
  return { key, certificate, tlsFingerprint };
}

/**
 * Load immutable enrolled TLS identity, or reserve and create it once on a
 * previously untouched private runtime. Existing partial, malformed, expired
 * or different-host material is never replaced or silently deleted.
 * The clock option exists for synthetic tests, not end-user/API overrides.
 */
export function loadOrCreateRemoteCertificate({ runtime, host, allowTestLoopback = false, clock = Date.now }) {
  let parent, dir;
  try {
    const ip = hostBytes(host, allowTestLoopback);
    const now = nowMillis(clock);
    if (typeof runtime !== 'string' || !runtime || typeof process.getuid !== 'function' ||
        !flags.O_NOFOLLOW || !flags.O_DIRECTORY) denied();
    // Resolve parent aliases (e.g. macOS /var -> /private/var) only after
    // checking the runtime itself is a private regular directory.
    const runtimeInfo = fs.lstatSync(runtime, { bigint: true });
    directoryInfo(runtimeInfo);
    parent = openDirectory(fs.realpathSync(runtime));
    if (!sameObject(runtimeInfo, parent.info)) denied();
    const location = path.join(parent.dir, DIR);
    let created = false;
    try { fs.mkdirSync(location, { mode: 0o700 }); created = true; }
    catch (error) { if (error?.code !== 'EEXIST') throw error; }
    dir = openDirectory(location);
    checkDirectory(parent);
    if (created) {
      // Persist reservation FIRST, so partial material cannot be mistaken
      // for a never-enrolled runtime on next start.
      fs.fsyncSync(parent.fd);
      if (fs.readdirSync(dir.dir).length !== 0) invalid();
      const material = generate(ip, now);
      const fingerprint = verify(material.key, material.certificate, ip, host, now);
      publish(dir, KEY, material.key, MAX_KEY);
      publish(dir, CERT, material.certificate, MAX_CERT);
      publish(dir, MANIFEST, manifest(host, fingerprint), MAX_MANIFEST);
      fs.fsyncSync(dir.fd);
    }
    const current = nowMillis(clock);
    if (current < now) fail('REMOTE_CERTIFICATE_CLOCK_DENIED');
    const material = load(dir, host, ip, current);
    checkDirectory(parent);
    return material;
  } catch (error) {
    if (error instanceof RemoteCertificateError) throw error;
    denied();
  } finally {
    if (dir) { try { fs.closeSync(dir.fd); } catch {} }
    if (parent) { try { fs.closeSync(parent.fd); } catch {} }
  }
}
