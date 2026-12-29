import { createHash, randomBytes, timingSafeEqual } from 'node:crypto';

// Narrow adaptation of Orca's endpoint validation rules (length, controls,
// userinfo, wildcard rejection), MIT, Copyright (c) 2026 Lovecast Inc.
// https://github.com/stablyai/orca/blob/392dfc48ba07cee8aadec3bd084bc99389529d92/src/shared/network/pairing-url.ts
// Axis intentionally accepts only canonical HTTPS RFC1918 IPv4 endpoints.
// This module creates no listener, certificate, device or persisted credential.
const MAX_ENDPOINT = 128;
const TTL_MS = 5 * 60 * 1000;
const HEX_256 = /^[0-9a-f]{64}$/;
const CODE = /^[A-Za-z0-9_-]{43}$/;
const SCOPE_KEYS = ['endpoint', 'tlsFingerprint', 'runtimeId', 'journalId'];
const INVITE_KEYS = ['v', ...SCOPE_KEYS, 'code', 'expiresAt'];

export function validateRemoteEndpoint(value, { allowTestLoopback = false } = {}) {
  if (typeof value !== 'string' || value.length > MAX_ENDPOINT || /[\x00-\x20\x7f]/.test(value)) return null;
  // Match before parsing: URL parsers may normalize alternate IPv4 encodings,
  // backslashes, dot segments, and default ports that we should reject instead.
  const match = /^https:\/\/((?:0|[1-9]\d{0,2})(?:\.(?:0|[1-9]\d{0,2})){3}):([1-9]\d{3,4})$/.exec(value);
  if (!match || match[0] !== value) return null;
  const octets = match[1].split('.').map(Number), port = Number(match[2]);
  if (octets.some(n => n > 255) || port < 1024 || port > 65535) return null;
  const [a, b] = octets;
  const privateIPv4 = a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168);
  if (!privateIPv4 && !(allowTestLoopback === true && match[1] === '127.0.0.1')) return null;
  return value;
}

function exactObject(value, keys) {
  if (value === null || typeof value !== 'object' || Array.isArray(value) ||
      ![Object.prototype, null].includes(Object.getPrototypeOf(value))) return false;
  const own = Reflect.ownKeys(value);
  return own.length === keys.length && keys.every(k => {
    const d = Object.getOwnPropertyDescriptor(value, k);
    return d && Object.hasOwn(d, 'value') && d.enumerable;
  });
}
function isHex(value) { return typeof value === 'string' && value.length === 64 && HEX_256.test(value); }
function scopeValid(value, allowTestLoopback) {
  return validateRemoteEndpoint(value.endpoint, { allowTestLoopback }) !== null &&
    [value.tlsFingerprint, value.runtimeId, value.journalId].every(isHex);
}
function validTime(value) { return Number.isSafeInteger(value) && value >= 0; }
function validCode(value) {
  return typeof value === 'string' && value.length === 43 && CODE.test(value) &&
    Buffer.from(value, 'base64url').toString('base64url') === value;
}
function hash(code) { return createHash('sha256').update(code, 'utf8').digest(); }

// Serialized invitation format (JSON data, not URL query/path). Caller will
// transfer it explicitly and establish TLS pinning before sending it. Do not
// log invitations: `code` is a short-lived bearer secret.
export function validateRemoteInvitation(value, { allowTestLoopback = false } = {}) {
  return exactObject(value, INVITE_KEYS) && value.v === 1 &&
    scopeValid(value, allowTestLoopback) && validCode(value.code) && validTime(value.expiresAt);
}

export class RemotePairingInvitations {
  #scope;
  #clock;
  #allowTestLoopback;
  #active = null;
  #closed = false;
  #lastTime = -1;

  constructor(scope, { clock = Date.now, allowTestLoopback = false } = {}) {
    if (!exactObject(scope, SCOPE_KEYS) || !scopeValid(scope, allowTestLoopback) || typeof clock !== 'function') {
      throw new TypeError('Invalid remote pairing scope');
    }
    this.#scope = Object.freeze({ ...scope });
    this.#clock = clock;
    this.#allowTestLoopback = allowTestLoopback === true;
  }

  #now() {
    const value = this.#clock();
    // A rollback or invalid clock cannot extend a live invitation.
    if (!validTime(value) || value > Number.MAX_SAFE_INTEGER - TTL_MS || value < this.#lastTime) {
      this.#active = null;
      throw new Error('Remote pairing clock unavailable');
    }
    this.#lastTime = value;
    return value;
  }

  issue() {
    if (this.#closed) throw new Error('Remote pairing closed');
    const expiresAt = this.#now() + TTL_MS;
    const code = randomBytes(32).toString('base64url');
    // Only hash and expiry retained, issuing replaces previous invitation.
    this.#active = { hash: hash(code), expiresAt };
    return Object.freeze({ v: 1, ...this.#scope, code, expiresAt });
  }

  // Only call this on a verified TLS request whose actual server identity is
  // the frozen scope supplied to this instance. Untrusted request fields must
  // NOT be used to construct that scope. Consumption grants no device by itself.
  // Single-process synchronous check-and-consume; future persistence/limits and
  // device issuance belong to the HTTPS integration layer.
  consume(invitation) {
    if (this.#closed || !validateRemoteInvitation(invitation, { allowTestLoopback: this.#allowTestLoopback })) return false;
    const current = this.#now();
    const active = this.#active;
    if (!active) return false;
    if (current >= active.expiresAt) { this.#active = null; return false; }
    if (invitation.expiresAt !== active.expiresAt ||
        SCOPE_KEYS.some(key => invitation[key] !== this.#scope[key]) ||
        !timingSafeEqual(hash(invitation.code), active.hash)) return false;
    this.#active = null;
    return true;
  }

  close() { this.#closed = true; this.#active = null; }
}
