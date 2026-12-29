import test from 'node:test';
import assert from 'node:assert/strict';
import { RemotePairingInvitations, validateRemoteEndpoint, validateRemoteInvitation } from '../services/host/remote_pairing.mjs';

const scope = Object.freeze({
  endpoint: 'https://192.168.42.5:8789',
  tlsFingerprint: 'a'.repeat(64),
  runtimeId: 'b'.repeat(64),
  journalId: 'c'.repeat(64),
});
const fixture = (otherScope = scope, options = {}) => {
  let time = 1000;
  const invitations = new RemotePairingInvitations(otherScope, { clock: () => time, ...options });
  return { invitations, advance: n => { time += n; }, set: value => { time = value; } };
};

test('only canonical HTTPS RFC1918 IPv4 and explicit valid nonprivileged ports', () => {
  for (const endpoint of [scope.endpoint, 'https://10.0.0.2:1024', 'https://172.16.0.1:65535', 'https://172.31.254.1:12345']) {
    assert.equal(validateRemoteEndpoint(endpoint), endpoint);
  }
  for (const endpoint of [null, {}, '', 'https://192.168.42.5', 'https://192.168.42.5:443',
    'https://192.168.42.5:65536', 'https://192.168.42.5:08789', 'https://192.168.42.5:8789/',
    'https://192.168.42.5:8789?x=1', 'https://192.168.42.5:8789#x', 'https://192.168.42.5:8789/path',
    'https://192.168.42.5:8789\\evil', 'https://user@192.168.42.5:8789', 'https://host:secret@192.168.42.5:8789',
    'https://192.168.42.5:8789\n', ' https://192.168.42.5:8789', 'https://192.168.42.5:8789\x00',
    'HTTPs://192.168.42.5:8789', 'http://192.168.42.5:8789', 'wss://192.168.42.5:8789',
    'https://192.168.042.5:8789', 'https://192.168.42:8789', 'https://0xc0a82a05:8789', 'https://3232246277:8789',
    'https://192.168.42.256:8789', 'https://192.169.42.5:8789', 'https://172.15.0.1:8789', 'https://172.32.0.1:8789',
    'https://8.8.8.8:8789', 'https://100.64.0.1:8789', 'https://169.254.1.2:8789', 'https://0.0.0.0:8789',
    'https://[::]:8789', 'https://[::ffff:192.168.42.5]:8789', 'https://localhost:8789', 'https://example.test:8789',
    'https://*:8789', 'https://127.0.0.1:8789', 'x'.repeat(129)]) {
    assert.equal(validateRemoteEndpoint(endpoint), null, String(endpoint));
  }
});

test('loopback only when explicitly opting in to isolated fixture, no aliases', () => {
  const endpoint = 'https://127.0.0.1:8789';
  assert.equal(validateRemoteEndpoint(endpoint, { allowTestLoopback: 'true' }), null);
  assert.equal(validateRemoteEndpoint(endpoint, { allowTestLoopback: true }), endpoint);
  assert.equal(validateRemoteEndpoint('https://127.0.0.2:8789', { allowTestLoopback: true }), null);
  assert.throws(() => fixture({ ...scope, endpoint }), /Invalid remote pairing scope/);
  const { invitations } = fixture({ ...scope, endpoint }, { allowTestLoopback: true });
  const invite = invitations.issue();
  assert.equal(validateRemoteInvitation(invite), false);
  assert.equal(validateRemoteInvitation(invite, { allowTestLoopback: true }), true);
  assert.equal(invitations.consume(invite), true);
});

test('strict scope, invitation format, secret retained only in returned invitation', () => {
  for (const invalid of [{ ...scope, extra: 1 }, { ...scope, tlsFingerprint: 'A'.repeat(64) },
    { ...scope, runtimeId: 'b'.repeat(63) }, { ...scope, journalId: null }, { ...scope, endpoint: 'http://192.168.42.5:8789' }]) {
    assert.throws(() => fixture(invalid), /Invalid remote pairing scope/);
  }
  const { invitations } = fixture(), invite = invitations.issue();
  assert.equal(invite.v, 1); assert.equal(invite.expiresAt, 301000);
  assert.equal(Buffer.from(invite.code, 'base64url').length, 32);
  assert.equal(validateRemoteInvitation(invite), true);
  assert.equal(validateRemoteInvitation(JSON.parse(JSON.stringify(invite))), true);
  assert.equal(Object.isFrozen(invite), true);
  assert.equal(Object.keys(invitations).length, 0);
  const { journalId: omitted, ...missing } = invite;
  for (const malformed of [null, [], missing, { ...invite, v: 2 }, { ...invite, extra: true },
    { ...invite, code: 'A'.repeat(42) }, { ...invite, code: 'A'.repeat(42) + 'B' },
    { ...invite, code: invite.code + '=' }, { ...invite, expiresAt: '301000' }, { ...invite, expiresAt: NaN },
    { ...invite, expiresAt: -1 }, { ...invite, expiresAt: Number.MAX_SAFE_INTEGER + 1 },
    Object.create(invite), { ...invite, get code() { throw new Error('getter must not run'); } }]) {
    assert.equal(validateRemoteInvitation(malformed), false);
    assert.equal(invitations.consume(malformed), false);
  }
  assert.equal(invitations.consume(invite), true);
  assert.equal(invitations.consume(invite), false);
});

test('exact frozen scope and expiry binding, wrong fields cannot consume valid invitation', () => {
  const supplied = { ...scope }, { invitations } = fixture(supplied), invite = invitations.issue();
  supplied.tlsFingerprint = 'd'.repeat(64);
  for (const substituted of [{ endpoint: 'https://192.168.42.6:8789' }, { tlsFingerprint: 'd'.repeat(64) },
    { runtimeId: 'e'.repeat(64) }, { journalId: 'f'.repeat(64) }, { expiresAt: invite.expiresAt + 1 },
    { code: 'A'.repeat(43) }]) assert.equal(invitations.consume({ ...invite, ...substituted }), false);
  const other = fixture({ ...scope, journalId: 'f'.repeat(64) }).invitations;
  other.issue();
  assert.equal(other.consume(invite), false);
  assert.equal(invitations.consume(invite), true);
});

test('strict expiry, single active invite, restart and explicit close do not resurrect', () => {
  const { invitations, advance } = fixture();
  const first = invitations.issue(), second = invitations.issue();
  assert.notEqual(first.code, second.code);
  assert.equal(invitations.consume(first), false);
  assert.equal(fixture().invitations.consume(second), false);
  advance(299999);
  assert.equal(invitations.consume(second), true);
  const third = invitations.issue();
  advance(300000);
  assert.equal(invitations.consume(third), false);
  const fourth = invitations.issue();
  invitations.close();
  assert.equal(invitations.consume(fourth), false);
  assert.throws(() => invitations.issue(), /Remote pairing closed/);
});

test('invalid/rolled-back clock fails closed and loses active invite', () => {
  const { invitations, advance, set } = fixture(), invite = invitations.issue();
  advance(-1);
  assert.throws(() => invitations.consume(invite), /Remote pairing clock unavailable/);
  advance(2);
  assert.equal(invitations.consume(invite), false);
  const second = invitations.issue();
  set(NaN);
  assert.throws(() => invitations.consume(second), /Remote pairing clock unavailable/);
  set(1002);
  assert.equal(invitations.consume(second), false);
});
