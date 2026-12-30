import assert from 'node:assert/strict';
import test from 'node:test';
import {setTimeout as delay} from 'node:timers/promises';
import {
  createSyntheticProcessSupervisor, SyntheticProcessError,
} from '../services/host/synthetic_process_supervisor.mjs';

const code = expected => error =>
  error instanceof SyntheticProcessError && error.code === expected;
const owner = Object.freeze({});
const other = Object.freeze({});
const request = (requestId, scenario = 'success') => ({
  requestId,
  scope:{actorId:'fixture-actor',engineId:'synthetic-engine',projectId:'fixture-project',sessionId:'fixture-session'},
  input:{fixture:'axis-synthetic-child/v1',scenario},
});
function fixture(t, timeoutMs = 1000) {
  const calls = [], handles = [];
  const supervisor = createSyntheticProcessSupervisor({
    timeoutMs,
    authorize(ctx, intent) {
      calls.push(intent);
      return ctx === owner && intent.request.scope.actorId === 'fixture-actor' &&
        intent.request.scope.projectId === 'fixture-project' &&
        intent.request.scope.sessionId === 'fixture-session' &&
        ['dispatch-synthetic-once','cancel-synthetic-once'].includes(intent.operation);
    },
  });
  const start = (raw,ctx=owner) => {
    const h = supervisor.start(ctx,raw);
    handles.push(h);
    return h;
  };
  t.after(async () => {
    for (const h of handles) h.cancel(owner);
    await Promise.all(handles.map(h => h.result));
  });
  return {start, calls, supervisor};
}
async function waitFor(check, ms = 1200) {
  const until = Date.now() + ms;
  do {
    if (check()) return;
    await delay(10);
  } while (Date.now() < until);
  throw Error('fixture condition timeout');
}
function assertNoReplay(f, raw) {
  assert.throws(() => f.start(raw), code('request_already_dispatched'));
  assert.throws(() => f.start({...raw, input:{...raw.input,scenario:'success'}}), code('request_already_dispatched'));
}

test('fixed synthetic executable succeeds: safe cwd/environment, bounded lines, immutable scope and terminal', {timeout:5000}, async t => {
  const f = fixture(t), raw = request('success'), h = f.start(raw);
  raw.scope.projectId = 'changed-after-dispatch';
  raw.input.scenario = 'failure';
  const r = await h.result;
  assert.equal(r.status,'succeeded');
  assert.equal(r.reason,'exit');
  assert.equal(r.started,true);
  assert.equal(r.exitCode,0);
  assert.equal(r.signal,null);
  assert.equal(r.terminationVerified,true);
  assert.equal(r.effectOutcome,'synthetic_completed');
  assert.equal(r.cleanup,'removed');
  assert.deepEqual(r.stdout,['fixture-environment-restricted','fixture-cwd-disposable','fixture-completed']);
  assert.deepEqual(r.stderr,['fixture-note']);
  assert.equal(r.scope.projectId,'fixture-project');
  assert.equal(h.snapshot(),r);
  assert.ok(Object.isFrozen(r) && Object.isFrozen(r.scope) && Object.isFrozen(r.stdout));
  assert.ok(Object.isFrozen(f.calls[0]) && Object.isFrozen(f.calls[0].request) &&
    Object.isFrozen(f.calls[0].request.scope) && Object.isFrozen(f.calls[0].request.input));
  assert.equal(f.calls[0].request.input.scenario,'success');
  assert.equal(h.cancel(owner),false);
  assertNoReplay(f,request('success'));
});

test('explicit exact authorization rejects role claims, foreign project and arbitrary execution input', async t => {
  const f = fixture(t);
  assert.throws(() => f.start(request('fake'), {id:'host-admin',role:'admin'}), code('synthetic_authority_required'));
  assert.throws(() => f.start({...request('scope'),scope:{...request('scope').scope,projectId:'foreign'}}),
    code('synthetic_authority_required'));
  for (const invalid of [
    {...request('a'), command:'echo hello'},
    {...request('b'), cwd:'/untrusted'},
    {...request('c'), env:{PATH:'/untrusted'}},
    {...request('d'), input:{...request('d').input, argv:['--eval']}},
    request('e','arbitrary executable'),
    {...request('f'),input:{fixture:'external-cli',scenario:'success'}},
    {...request('g'),scope:{...request('g').scope,engineId:'real-engine'}},
    {...request('h'),scope:{...request('h').scope,role:'admin'}},
    request('has\ncontrol'),
    {...request('i'), get input() { throw Error('getter must not run'); }},
  ]) assert.throws(() => f.start(invalid), code('invalid_synthetic_request'));
  const asynchronous = createSyntheticProcessSupervisor({authorize:async () => true});
  assert.throws(() => asynchronous.start(owner,request('async')),code('synthetic_authority_required'));
  // Invalid/denied input never burns a request ID or starts a process; a new
  // explicit, authorized request may still use that unused ID.
  assert.equal((await f.start(request('fake')).result).status,'succeeded');
});

test('nonzero exit is known process failure, not proof that effects never happened; no replay', async t => {
  const f = fixture(t), raw = request('failure','failure'), r = await f.start(raw).result;
  assert.equal(r.status,'failed');
  assert.equal(r.reason,'exit');
  assert.equal(r.exitCode,7);
  assert.equal(r.started,true);
  assert.equal(r.effectOutcome,'unknown');
  assert.equal(r.terminationVerified,true);
  assert.equal(r.cleanup,'removed');
  assert.deepEqual(r.stdout,['fixture-started']);
  assert.deepEqual(r.stderr,['fixture-failed']);
  assertNoReplay(f,raw);
});

test('deadline stops direct child, terminal outcome unknown and no repeat dispatch', {timeout:5000}, async t => {
  const f = fixture(t,250), raw = request('timeout','timeout'), h = f.start(raw);
  const r = await h.result;
  assert.equal(r.phase,'terminal');
  assert.equal(r.status,'unknown');
  assert.equal(r.reason,'deadline');
  assert.equal(r.started,true);
  assert.equal(r.terminationVerified,true);
  assert.equal(r.effectOutcome,'unknown');
  assert.equal(r.cleanup,'removed');
  assert.deepEqual(r.stdout,['fixture-ready']);
  assertNoReplay(f,raw);
  await delay(100);
  assert.equal(h.snapshot(),r);
});

test('stdout, stderr, line overflow and control output are bounded and fail closed without retry', {timeout:5000}, async t => {
  const f = fixture(t);
  for (const [scenario,reason] of [
    ['overflow_stdout','stdout_channel_overflow'],
    ['overflow_stderr','stderr_channel_overflow'],
    ['overflow_line','stdout_line_overflow'],
    ['invalid_output','stdout_invalid_output'],
  ]) {
    const raw = request(scenario,scenario), h = f.start(raw), r = await h.result;
    assert.equal(r.status,'unknown',scenario);
    assert.equal(r.reason,reason,scenario);
    assert.equal(r.terminationVerified,true,scenario);
    assert.equal(r.effectOutcome,'unknown',scenario);
    assert.equal(r.cleanup,'removed',scenario);
    for (const lines of [r.stdout,r.stderr]) {
      assert.ok(lines.every(line => Buffer.byteLength(line) <= 256 && !/[\u0000-\u001f\u007f]/.test(line)));
      assert.ok(Buffer.byteLength(lines.join('\n')) <= 4096);
    }
    assertNoReplay(f,raw);
    assert.equal(h.snapshot(),r);
  }
});

test('authenticated explicit cancellation seals output before signal; late output cannot resurrect terminal', {timeout:5000}, async t => {
  const f = fixture(t), raw = request('late','late_output'), h = f.start(raw);
  await waitFor(() => h.snapshot().stdout.includes('fixture-ready'));
  assert.equal(h.snapshot().phase,'running');
  assert.throws(() => h.cancel(other),code('synthetic_authority_required'));
  assert.equal(h.cancel(owner),true);
  assert.equal(h.cancel(owner),false);
  assert.equal(h.snapshot().phase,'stopping');
  const r = await h.result;
  assert.equal(r.status,'unknown');
  assert.equal(r.reason,'cancelled');
  assert.equal(r.effectOutcome,'unknown');
  assert.equal(r.terminationVerified,true);
  assert.equal(r.cleanup,'removed');
  assert.deepEqual(r.stdout,['fixture-ready']);
  assert.deepEqual(r.stderr,[]);
  // The child handles SIGTERM by emitting noise and exiting zero. That late
  // nominal success is deliberately not substituted for the cancelled result.
  assert.equal(r.exitCode,0);
  await delay(150);
  assert.equal(h.snapshot(),r);
  assertNoReplay(f,raw);
});

test('single flight refuses concurrent dispatch; TERM-resistant child is killed and later explicit new ID works', {timeout:5000}, async t => {
  const f = fixture(t), raw = request('ignore','ignore_term'), h = f.start(raw);
  await waitFor(() => h.snapshot().stdout.includes('fixture-ready'));
  assert.throws(() => f.start(request('next')),code('synthetic_busy'));
  assertNoReplay(f,raw);
  assert.equal(h.cancel(owner),true);
  const r = await h.result;
  assert.equal(r.status,'unknown');
  assert.equal(r.reason,'cancelled');
  assert.equal(r.signal,'SIGKILL');
  assert.equal(r.terminationVerified,true);
  assert.equal(r.effectOutcome,'unknown');
  assert.equal(r.cleanup,'removed');
  assertNoReplay(f,raw);
  assert.equal((await f.start(request('next')).result).status,'succeeded');
});

test('unexpected signal is unknown, no implicit restart or same-ID retry', async t => {
  const f = fixture(t), raw = request('signal','signal'), h = f.start(raw), r = await h.result;
  assert.equal(r.status,'unknown');
  assert.equal(r.reason,'signal');
  assert.equal(r.signal,'SIGTERM');
  assert.equal(r.started,true);
  assert.equal(r.effectOutcome,'unknown');
  assert.equal(r.terminationVerified,true);
  assert.equal(r.cleanup,'removed');
  assertNoReplay(f,raw);
});

test('immediate cancel before first output is sealed and still consumes the accepted one-shot ID', async t => {
  const f = fixture(t), raw = request('immediate','timeout'), h = f.start(raw);
  assert.equal(h.cancel(owner),true);
  const r = await h.result;
  assert.equal(r.status,'unknown');
  assert.equal(r.reason,'cancelled');
  assert.equal(r.effectOutcome,'unknown');
  assert.equal(r.terminationVerified,true);
  assert.equal(r.cleanup,'removed');
  assert.deepEqual(r.stdout,[]);
  assert.deepEqual(r.stderr,[]);
  assertNoReplay(f,raw);
  assert.equal(h.snapshot(),r);
});
