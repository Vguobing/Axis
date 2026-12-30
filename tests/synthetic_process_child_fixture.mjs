// Fixed, fixture-only executable. No external commands, file contents, writes,
// stdin, network, child/descendant processes, env values or user payloads.
import {basename} from 'node:path';
const scenario = process.argv[2];
// Darwin may inject __CF_USER_TEXT_ENCODING even when spawn's env is {}.
// No env value is read or forwarded; unexpected names fail closed.
const safeEnv = Object.keys(process.env).every(key =>
  process.platform === 'darwin' && key === '__CF_USER_TEXT_ENCODING');
if (process.argv.length !== 3 || !safeEnv ||
    !basename(process.cwd()).startsWith('axis-synthetic-child-')) {
  console.error('fixture-context-rejected');
  process.exitCode = 9;
} else {
  switch (scenario) {
    case 'success':
      process.stdout.write('fixture-environment-restricted\nfixture-cwd-disposable\nfixture-completed\n');
      process.stderr.write('fixture-note\n');
      break;
    case 'failure':
      process.stdout.write('fixture-started\n');
      process.stderr.write('fixture-failed\n');
      process.exitCode = 7;
      break;
    case 'timeout':
      process.stdout.write('fixture-ready\n');
      setInterval(() => {}, 1000);
      break;
    case 'overflow_stdout':
      process.stdout.write(('x'.repeat(20)+'\n').repeat(250));
      setInterval(() => {}, 1000);
      break;
    case 'overflow_stderr':
      process.stderr.write(('y'.repeat(20)+'\n').repeat(250));
      setInterval(() => {}, 1000);
      break;
    case 'overflow_line':
      process.stdout.write('z'.repeat(257));
      setInterval(() => {}, 1000);
      break;
    case 'invalid_output':
      process.stdout.write(Buffer.from([27,91,51,49,109]));
      setInterval(() => {}, 1000);
      break;
    case 'late_output':
      process.on('SIGTERM', () => {
        process.stdout.write('late-stdout\n');
        process.stderr.write('late-stderr\n');
        setTimeout(() => process.exit(0), 25);
      });
      process.stdout.write('fixture-ready\n');
      setInterval(() => {}, 1000);
      break;
    case 'ignore_term':
      process.on('SIGTERM', () => {});
      process.stdout.write('fixture-ready\n');
      setInterval(() => {}, 1000);
      break;
    case 'signal':
      process.kill(process.pid,'SIGTERM');
      break;
    default:
      console.error('fixture-scenario-rejected');
      process.exitCode = 9;
  }
}
