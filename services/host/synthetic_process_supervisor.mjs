// Synthetic-only process lifecycle proof. This is NOT a real CLI runner or an
// execution authorization service. Do not wire into production engine routes.
// No arbitrary command, arguments, environment, stdin, working directory or
// shell. The sole executable is this Node runtime and a repository test fixture.
// The supplied synchronous authority must be a trusted, authenticated host
// verifier; role labels/IDs alone do not grant dispatch.
//
// We supervise one direct child, not a process tree. The fixture deliberately
// has no descendants. SIGTERM/SIGKILL do not prove descendant containment or
// absence of effects; interrupted/abnormal runs are unknown and never replay.
// Unverified exit or pipe closure poisons the supervisor, preserves cwd, and
// returns a bounded unknown result. A real runner needs separately reviewed
// process-tree/OS sandbox containment, durable request journal, resource limits,
// exact native authorization, and outcome recovery. Ledger here is in-memory;
// no cross-process/restart exactly-once claim.
import { spawn } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join, basename } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  mkdtempSync, realpathSync, chmodSync, lstatSync, rmdirSync,
} from 'node:fs';

const FIXTURE = fileURLToPath(new URL('../../tests/synthetic_process_child_fixture.mjs', import.meta.url));
const FIXTURE_ID = 'axis-synthetic-child/v1';
const SCENARIOS = new Set([
  'success', 'failure', 'timeout', 'overflow_stdout', 'overflow_stderr',
  'overflow_line', 'invalid_output', 'late_output', 'ignore_term', 'signal',
]);
const ID = /^[A-Za-z0-9_-]{1,128}$/;
const validId = v => typeof v === 'string' && ID.exec(v)?.[0] === v;
const MAX_RUNS = 64; // no eviction: old accepted request IDs cannot re-dispatch
const MAX_CHANNEL_BYTES = 4096;
const MAX_LINE_BYTES = 256;
const TERM_GRACE_MS = 100;
const STOP_DEADLINE_MS = 550;
const PIPE_GRACE_MS = 180;

export class SyntheticProcessError extends Error {
  constructor(code) { super(code); this.name = 'SyntheticProcessError'; this.code = code; }
}
const fail = code => { throw new SyntheticProcessError(code); };
function fields(value, keys) {
  if (!value || typeof value !== 'object') return null;
  try {
    if (![Object.prototype, null].includes(Object.getPrototypeOf(value))) return null;
    const data = Object.getOwnPropertyDescriptors(value);
    if (Reflect.ownKeys(data).length !== keys.length ||
        keys.some(k => !Object.hasOwn(data,k) || !Object.hasOwn(data[k],'value'))) return null;
    return Object.fromEntries(keys.map(k => [k,data[k].value]));
  } catch { return null; }
}
function parseRequest(raw) {
  const r = fields(raw, ['requestId','scope','input']);
  const scope = r && fields(r.scope, ['actorId','engineId','projectId','sessionId']);
  const input = r && fields(r.input, ['fixture','scenario']);
  if (!r || !validId(r.requestId) || !scope || !input ||
      ![scope.actorId,scope.projectId,scope.sessionId].every(validId) ||
      scope.engineId !== 'synthetic-engine' || input.fixture !== FIXTURE_ID ||
      !SCENARIOS.has(input.scenario)) fail('invalid_synthetic_request');
  return Object.freeze({requestId:r.requestId,scope:Object.freeze(scope),input:Object.freeze(input)});
}
function directoryIdentity(p) {
  const s = lstatSync(p, {bigint:true});
  if (!s.isDirectory() || s.isSymbolicLink() || s.dev <= 0n || s.ino <= 0n || s.birthtimeNs <= 0n) {
    throw Error('fixture directory identity unavailable');
  }
  return [s.dev,s.ino,s.birthtimeNs].map(String).join(':');
}
function makeCwd() {
  const p = mkdtempSync(join(realpathSync.native(tmpdir()), 'axis-synthetic-child-'));
  try {
    if (realpathSync.native(p) !== p || !basename(p).startsWith('axis-synthetic-child-')) throw Error();
    chmodSync(p, 0o700);
    return {path:p, identity:directoryIdentity(p)};
  } catch {
    // Preserve on uncertainty, never recursively delete a path.
    throw Error('fixture cwd unavailable');
  }
}
function cleanupCwd(cwd, safe) {
  if (!cwd) return 'not_created';
  if (!safe) return 'preserved';
  try {
    if (realpathSync.native(cwd.path) !== cwd.path || directoryIdentity(cwd.path) !== cwd.identity) {
      return 'preserved';
    }
    rmdirSync(cwd.path); // fixture writes no files; refuse nonempty/replaced dir
    return 'removed';
  } catch { return 'preserved'; }
}
const outputState = () => ({bytes:0, partial:[], lines:[]});
const freezeLines = collector => Object.freeze([...collector.lines]);
function consume(collector, chunk) {
  // Never retain the over-limit chunk or incomplete lines past a terminal.
  // Binary, ANSI escapes, CR and other controls are not UI/log-safe fixture data.
  if (!Buffer.isBuffer(chunk)) return 'invalid_output';
  if (chunk.length > MAX_CHANNEL_BYTES - collector.bytes) return 'channel_overflow';
  collector.bytes += chunk.length;
  for (const byte of chunk) {
    if (byte === 10) {
      collector.lines.push(Buffer.from(collector.partial).toString('ascii'));
      collector.partial = [];
    } else {
      if (byte < 32 || byte > 126) return 'invalid_output';
      if (collector.partial.length >= MAX_LINE_BYTES) return 'line_overflow';
      collector.partial.push(byte);
    }
  }
  return null;
}
function completePartial(collector) {
  if (collector.partial.length) collector.lines.push(Buffer.from(collector.partial).toString('ascii'));
  collector.partial = [];
}
const knownCode = value => Number.isSafeInteger(value) && value >= 0 && value <= 255 ? value : null;
const knownSignal = value => typeof value === 'string' && /^SIG[A-Z0-9]{1,12}$/.test(value) ? value : null;

export function createSyntheticProcessSupervisor({authorize, timeoutMs = 1200} = {}) {
  if (typeof authorize !== 'function' || !Number.isSafeInteger(timeoutMs) ||
      timeoutMs < 100 || timeoutMs > 5000) fail('invalid_supervisor');
  const seen = new Set();
  let active = false, poisoned = false;
  function requireAuthority(context, operation, request) {
    let allowed;
    try { allowed = authorize(context,Object.freeze({operation,request})); }
    catch { fail('synthetic_authority_required'); }
    if (allowed instanceof Promise) Promise.prototype.then.call(allowed,undefined,() => {});
    if (allowed !== true) fail('synthetic_authority_required');
  }

  function start(context, raw) {
    const request = parseRequest(raw);
    requireAuthority(context,'dispatch-synthetic-once',request);
    if (poisoned) fail('supervisor_unavailable');
    if (seen.has(request.requestId)) fail('request_already_dispatched');
    if (seen.size >= MAX_RUNS) fail('synthetic_capacity');
    if (active) fail('synthetic_busy');
    // Reserve before any spawn attempt. No removal or retry even on spawn error.
    seen.add(request.requestId);
    active = true;
    const stdout = outputState(), stderr = outputState();
    let phase = 'starting', cwd, child, spawnSeen = false, exitSeen = false;
    let cwdSetupUncertain = false;
    let exitCode = null, signal = null, stopReason = null, settled = false;
    let deadlineTimer, termTimer, hardTimer, pipeTimer, terminal;
    let resolve;
    const result = new Promise(done => { resolve = done; });
    function snapshot() {
      return terminal ?? Object.freeze({
        phase, requestId:request.requestId,
        stdout:freezeLines(stdout),stderr:freezeLines(stderr),
      });
    }
    function finalize(status, reason, terminationVerified, cleanupSafe) {
      if (settled) return;
      settled = true; // all following events are ignored forever
      phase = 'terminal';
      for (const timer of [deadlineTimer,termTimer,hardTimer,pipeTimer]) clearTimeout(timer);
      if (!terminationVerified) poisoned = true;
      const cleanup = cwdSetupUncertain ? 'preserved' : cleanupCwd(cwd, cleanupSafe);
      if (cleanup === 'preserved') poisoned = true;
      active = false;
      terminal = Object.freeze({
        phase, requestId:request.requestId, scope:request.scope, status, reason,
        started:spawnSeen || (status !== 'not_started' ? null : false),
        // Even a nonzero exit may have performed effects. This proof exposes
        // only process status; neither exit nor cancellation proves rollback.
        effectOutcome:status === 'not_started' ? 'not_started' :
          status === 'succeeded' ? 'synthetic_completed' : 'unknown',
        terminationVerified, exitCode, signal, cleanup,
        stdout:freezeLines(stdout),stderr:freezeLines(stderr),
      });
      resolve(terminal);
    }
    function sendSignal(name) {
      if (!child || exitSeen || settled) return;
      try { child.kill(name); } catch { /* hard deadline decides uncertainty */ }
    }
    function requestStop(reason) {
      if (settled || stopReason) return false;
      stopReason = reason;
      phase = 'stopping'; // seal output immediately, including late SIGTERM data
      sendSignal('SIGTERM');
      termTimer = setTimeout(() => sendSignal('SIGKILL'), TERM_GRACE_MS);
      hardTimer = setTimeout(() => {
        if (settled) return;
        // Pipes may remain open despite direct-child exit (e.g. inherited
        // descriptors in real descendants). This isolated proof cannot attest
        // their closure; no further runs on this supervisor.
        poisoned = true;
        finalize('unknown', stopReason, exitSeen, false);
        child?.stdout?.destroy();
        child?.stderr?.destroy();
        child?.unref();
      }, STOP_DEADLINE_MS);
      return true;
    }
    const cancel = cancelContext => {
      requireAuthority(cancelContext,'cancel-synthetic-once',request);
      return requestStop('cancelled');
    };
    const handle = Object.freeze({requestId:request.requestId,result,snapshot,cancel});
    function onData(collector, channel, chunk) {
      if (settled || stopReason) return;
      const violation = consume(collector,chunk);
      if (violation) requestStop(channel + '_' + violation);
    }

    try {
      cwdSetupUncertain = true;
      cwd = makeCwd();
      cwdSetupUncertain = false;
      // The known repository fixture is trusted code, not a user-provided
      // path. Refuse observable alias/symlink substitution. Like any launch
      // from mutable source, this isn't a hostile filesystem TOCTOU fence.
      const fixturePath = realpathSync.native(FIXTURE);
      const fixtureStat = lstatSync(FIXTURE);
      if (fixturePath !== FIXTURE || !fixtureStat.isFile() || fixtureStat.isSymbolicLink()) {
        throw Error('invalid fixed fixture');
      }
      child = spawn(realpathSync.native(process.execPath), [fixturePath, request.input.scenario], {
        cwd:cwd.path, env:{}, shell:false, detached:false,
        stdio:['ignore','pipe','pipe'],
      });
    } catch {
      finalize('not_started','spawn_setup_failed',true,true);
      return handle;
    }
    child.once('spawn', () => { if (!settled) { spawnSeen = true; if (!stopReason) phase = 'running'; } });
    child.stdout.on('data', chunk => onData(stdout,'stdout',chunk));
    child.stderr.on('data', chunk => onData(stderr,'stderr',chunk));
    child.stdout.on('error', () => requestStop('stdout_error'));
    child.stderr.on('error', () => requestStop('stderr_error'));
    child.on('error', () => {
      if (settled) return;
      if (!spawnSeen && !stopReason) {
        // ChildProcess 'error' before 'spawn' means the process could not start.
        // Wait for close so stdio and cwd are not torn down prematurely.
        stopReason = 'spawn_failed';
        phase = 'stopping';
        hardTimer = setTimeout(() => {
          if (settled) return;
          poisoned = true;
          finalize('unknown','spawn_failed',false,false);
          child.stdout.destroy(); child.stderr.destroy(); child.unref();
        }, STOP_DEADLINE_MS);
      } else requestStop('process_error');
    });
    child.once('exit', (code, sig) => {
      if (settled) return;
      exitSeen = true; exitCode = knownCode(code); signal = knownSignal(sig);
      // Drain ordinary buffered stdio only until close. A lingering pipe may
      // not keep this supervisor waiting without bound.
      if (!stopReason) pipeTimer = setTimeout(() => requestStop('pipe_close_timeout'), PIPE_GRACE_MS);
    });
    child.once('close', (code, sig) => {
      if (settled) return;
      exitCode = knownCode(code); signal = knownSignal(sig);
      if (stopReason === 'spawn_failed' && !spawnSeen) {
        finalize('not_started',stopReason,true,true);
      } else if (stopReason) {
        // Lingering descriptors are suspicious even when they later close.
        // Preserve cwd and block new runs instead of assuming containment.
        finalize('unknown',stopReason,exitSeen,exitSeen && stopReason !== 'pipe_close_timeout');
      } else if (spawnSeen && exitSeen && signal === null && exitCode !== null) {
        completePartial(stdout); completePartial(stderr);
        finalize(exitCode === 0 ? 'succeeded' : 'failed','exit',true,true);
      } else {
        finalize('unknown',signal ? 'signal' : 'unverified_exit',exitSeen,exitSeen);
      }
    });
    deadlineTimer = setTimeout(() => requestStop('deadline'), timeoutMs);
    return handle;
  }
  return Object.freeze({start});
}
