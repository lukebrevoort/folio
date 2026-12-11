import { spawn } from 'node:child_process';
import { closeSync, fsyncSync, openSync, writeSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const evidence = process.argv[2];
const phases = new Map([
  ['host', 10_000], ['source', 10_000], ['sdk', 15_000],
  ['bun-version', 10_000], ['simulator', 20_000], ['import', 15_000],
  ['runner-key', 15_000], ['open', 75_000], ['teardown', 25_000],
]);
const sequence = [...phases.keys()];
const fixtureLimit = Number(process.env.FOLIO_TOUCH_WATCHDOG_CAP_MS ?? 75_000);
if (!Number.isSafeInteger(fixtureLimit) || fixtureLimit < 1 || fixtureLimit > 75_000) {
  process.exit(1);
}
const progress = openSync(join(evidence, 'watchdog.log'), 'ax', 0o600);
const driver = openSync(join(evidence, 'driver.log'), 'a', 0o600);
const worker = fileURLToPath(new URL('./touch-startup.mjs', import.meta.url));
const report = (phase, state) => {
  const line = `Touch watchdog ${phase} ${state}.\n`;
  writeSync(progress, line);
  fsyncSync(progress);
  writeSync(1, line);
};
let phase = 'worker';
let active = false;
let index = 0;
let timer;
let finished = false;
const child = spawn(process.execPath, [worker, join(evidence, 'phases.log')], {
  detached: true,
  stdio: ['ignore', driver, driver, 'pipe'],
});
closeSync(driver);

function finish(outcome, code, kill = false) {
  if (finished) return;
  finished = true;
  clearTimeout(timer);
  try {
    if (outcome) report(phase, outcome);
  } finally {
    if (kill && child.pid) {
      try { process.kill(-child.pid, 'SIGKILL'); } catch (error) {
        if (error.code !== 'ESRCH') {
          try { child.kill('SIGKILL'); } catch {}
        }
      }
    }
    child.stdio[3].destroy();
    closeSync(progress);
    process.exitCode = code;
  }
}

function arm(ms) {
  clearTimeout(timer);
  timer = setTimeout(() => finish('timed out', 124, true), Math.min(ms, fixtureLimit));
}
function protect(operation) {
  try { operation(); } catch (error) {
    // The shell directs supervisor stderr to the private driver log.
    console.error(error);
    finish(null, 1, true);
  }
}
protect(() => {
  report('worker', 'started');
  arm(10_000);
});
let pending = '';
child.stdio[3].setEncoding('utf8');
child.stdio[3].on('data', chunk => protect(() => {
  if (finished) return;
  pending += chunk;
  let newline;
  while ((newline = pending.indexOf('\n')) !== -1) {
    const event = pending.slice(0, newline);
    pending = pending.slice(newline + 1);
    const next = sequence[index];
    if (!active && next && event === `${next} started`) {
      phase = next;
      active = true;
      report(phase, 'started');
      arm(phases.get(phase));
    } else if (active && event === `${phase} completed`) {
      report(phase, 'completed');
      index++;
      active = false;
      phase = 'worker';
      arm(10_000);
    } else {
      finish('invalid progress', 1, true);
      return;
    }
  }
  if (pending.length > 64) finish('invalid progress', 1, true);
}));
child.on('error', () => finish('failed', 1, true));
child.on('close', code => {
  if (code === 0 && (index !== sequence.length || pending)) finish('incomplete', 1);
  else if (code === 3 && (index !== sequence.indexOf('open') || pending)) finish('incomplete', 1);
  else finish(code === 0 || code === 3 ? null : 'failed', code ?? 1);
});
process.on('SIGTERM', () => finish('interrupted', 143, true));
process.on('SIGINT', () => finish('interrupted', 130, true));
