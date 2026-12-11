import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const script = fileURLToPath(new URL('../../scripts/check-ipad-touch-startup.sh', import.meta.url));
const sim = '00112233-4455-6677-8899-aabbccddeeff';
const secret = 'synthetic-sensitive-environment-value';
const privatePath = '/private/var/example/sensitive-runner-path';
const noCache = 'No reusable runner cache. Cold runner signing was refused.';

function checkPreflight(scenario) {
  const root = mkdtempSync(join(tmpdir(), 'folio-touch-startup-'));
  try {
    const bin = join(root, 'bin');
    const exact = join(root, 'exact');
    const trace = join(root, 'trace');
    const parent = join(root, 'evidence');
    const scratch = join(root, 'scratch');
    for (const path of [bin, parent, scratch, join(exact, 'host/apple')]) mkdirSync(path, { recursive: true });
    writeFileSync(trace, '');
    if (scenario === 'zero-driver') {
      writeFileSync(join(bin, 'bun'), '#!/bin/bash\nif [[ "$1" == --version ]]; then echo 1.4.2; fi\n', { mode: 0o755 });
    } else {
      symlinkSync(process.execPath, join(bin, 'bun'));
    }
    const commands = {
      uname: 'case "$1" in -sm) echo Darwin arm64;; *) exit 99;; esac',
      git: 'test "$3" = rev-parse && test "$4" = HEAD && echo 26396c4acb2ac22328b0f72f84af28f460e73c75',
      xcrun: `
case "$*" in
  '--sdk iphonesimulator --show-sdk-version') echo 27.1 ;;
  'simctl list devices booted --json')
    echo '{"devices":{"fixture":[{"udid":"${sim}","state":"Booted","name":"iPad Test"}]}}' ;;
  *) exit 99 ;;
esac`,
      codesign: 'echo unexpected-signing >> "$FOLIO_TOUCH_TRACE"; exit 99',
    };
    for (const [command, body] of Object.entries(commands)) {
      writeFileSync(join(bin, command), '#!/bin/bash\n' + body + '\n', { mode: 0o755 });
    }
    if (scenario !== 'missing-cache') {
      const app = join(exact, 'target/touch-runner/0123456789abcdef/ExactTouches-Runner.app');
      const plugin = join(app, 'PlugIns/ExactTouches.xctest');
      mkdirSync(plugin, { recursive: true });
      writeFileSync(join(app, 'XCTRunner'), '');
      writeFileSync(join(plugin, 'ExactTouches'), '');
    }
    writeFileSync(join(exact, 'host/apple/touches.mjs'), `
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { appendFileSync, mkdirSync, readFileSync, rmSync, writeSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';

const scenario = process.env.FOLIO_TOUCH_SCENARIO;
function stall(name) {
  if (scenario === name) {
    console.error(process.env.MOCK_SECRET, process.env.MOCK_PRIVATE_PATH);
    // A synchronous stall also proves the timer lives outside the driver.
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0);
  }
}
export function runnerKey(device) {
  stall('runner-key-hang');
  if (scenario === 'compile-error') throw new Error(process.env.MOCK_PRIVATE_PATH);
  return { device, sdk: 'iphonesimulator', key: '0123456789abcdef' };
}
export async function openTouches(options) {
  assert.deepEqual(options, { udid: '${sim}', appId: 'com.lukebrevoort.folio', foldable: false });
  const log = join(tmpdir(), 'exact-touches-' + options.udid + '.log');
  appendFileSync(log, 'xctest start ' + process.env.MOCK_PRIVATE_PATH + '\\n');
  appendFileSync(process.env.FOLIO_TOUCH_TRACE, 'open\\n');
  stall('open-hang');
  if (scenario === 'invalid-progress') {
    writeSync(3, process.env.MOCK_SECRET + '\\n');
    await new Promise(() => setInterval(() => {}, 100));
  }
  if (scenario === 'outer-kill') {
    const progress = join(dirname(process.argv[2]), 'watchdog.log');
    for (let attempts = 0; attempts < 30; attempts++) {
      if (readFileSync(progress, 'utf8').includes('Touch watchdog open started.')) {
        process.kill(process.ppid, 'SIGKILL');
        process.exit(1);
      }
      await new Promise(resolve => setTimeout(resolve, 10));
    }
    throw Error('Missing durable open phase');
  }
  if (scenario === 'setup-error') throw new Error(process.env.MOCK_SECRET);
  if (scenario === 'phase-write-error') {
    // A directory at the log path forces a write error even for a privileged test user.
    rmSync(process.argv[2]);
    mkdirSync(process.argv[2]);
  }
  if (scenario === 'timeout' || scenario === 'phase-write-error') {
    throw new Error('the touch runner did not start (no hello in 30 s):\\n' + process.env.MOCK_SECRET);
  }
  if (scenario === 'cold-signing') {
    const signing = spawnSync('codesign', ['--sign', '-'], { encoding: 'utf8' });
    throw new Error('sign command status ' + signing.status + ': ' + signing.stderr);
  }
  return {
    async end() {
      appendFileSync(process.env.FOLIO_TOUCH_TRACE, 'end\\n');
      appendFileSync(log, 'xctest end ' + process.env.MOCK_SECRET + '\\n');
      stall('teardown-hang');
      return scenario === 'teardown-error' ? new Error(process.env.MOCK_PRIVATE_PATH) : null;
    },
  };
}
`);
    const result = spawnSync('bash', [script], {
      encoding: 'utf8',
      timeout: 5000,
      env: {
        ...process.env,
        PATH: bin + ':' + process.env.PATH,
        EXACT_ROOT: exact,
        EXACT_SIM: sim,
        FOLIO_TOUCH_EVIDENCE_PARENT: parent,
        FOLIO_TOUCH_SCENARIO: scenario,
        FOLIO_TOUCH_TRACE: trace,
        TMPDIR: scratch,
        MOCK_PRIVATE_PATH: privatePath,
        MOCK_SECRET: secret,
        FOLIO_TOUCH_WATCHDOG_CAP_MS: '500',
      },
    });
    if (result.error) throw result.error;
    const output = result.stdout + result.stderr;
    for (const value of [root, sim, privatePath, secret, 'MOCK_SECRET']) assert.ok(!output.includes(value));
    assert.deepEqual(readdirSync(scratch), []);
    const directories = readdirSync(parent);
    assert.equal(directories.length, 1);
    const evidence = join(parent, directories[0]);
    assert.equal(statSync(evidence).mode & 0o777, 0o700);
    const files = readdirSync(evidence).sort();
    assert.deepEqual(files, scenario === 'zero-driver'
      ? ['driver.log', 'phases.log', 'xctest.log']
      : ['driver.log', 'phases.log', 'watchdog.log', 'xctest.log']);
    for (const file of files) {
      const info = statSync(join(evidence, file));
      const replacedPhaseLog = scenario === 'phase-write-error' && file === 'phases.log';
      assert.equal(info.isDirectory(), replacedPhaseLog);
      assert.equal(info.mode & 0o777, replacedPhaseLog ? 0o700 : 0o600);
    }
    return {
      status: result.status, output, trace: readFileSync(trace, 'utf8'),
      driver: readFileSync(join(evidence, 'driver.log'), 'utf8'),
      progress: scenario === 'zero-driver' ? '' : readFileSync(join(evidence, 'watchdog.log'), 'utf8'),
      xctest: readFileSync(join(evidence, 'xctest.log'), 'utf8'),
    };
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

const start = `xctest start ${privatePath}\n`;
const finished = start + `xctest end ${secret}\n`;
const cases = [
  ['successful handshake and teardown', 'success', 0, 'handshake and teardown passed', 'open\nend\n', finished],
  ['returned teardown error', 'teardown-error', 1, 'teardown failed', 'open\nend\n', finished, privatePath],
  ['handshake timeout', 'timeout', 1, 'handshake failed', 'open\n', start, 'no hello in 30 s'],
  ['setup error', 'setup-error', 1, 'setup failed', 'open\n', start, secret],
  ['missing runner cache', 'missing-cache', 3, noCache, '', ''],
  ['cache key error', 'compile-error', 1, 'compile failed', '', '', privatePath],
  ['cold signing attempt', 'cold-signing', 1, 'setup failed', 'open\n', start, 'sign command status 125'],
  ['missing phase evidence', 'zero-driver', 1, 'without handshake and teardown evidence', '', ''],
];

for (const [name, scenario, status, marker, trace, xctest, driverMarker] of cases) {
  test(name, () => {
    const result = checkPreflight(scenario);
    assert.equal(result.status, status);
    assert.ok(result.output.includes(marker));
    assert.equal(result.trace, trace);
    assert.equal(result.xctest, xctest);
    if (driverMarker) assert.ok(result.driver.includes(driverMarker));
    if (status !== 0) assert.ok(!result.output.includes('handshake and teardown passed'));
  });
}

test('phase write failure preserves the original hello error first', () => {
  const result = checkPreflight('phase-write-error');
  assert.equal(result.status, 1);
  assert.equal(result.trace, 'open\n');
  assert.equal(result.xctest, start);
  const hello = result.driver.indexOf('the touch runner did not start (no hello in 30 s)');
  const phaseWrite = result.driver.indexOf('Could not record touch preflight phase:');
  assert.ok(hello >= 0 && phaseWrite > hello);
  assert.match(result.driver.slice(phaseWrite), /EISDIR/);
  assert.ok(!result.output.includes('handshake and teardown passed'));
  assert.ok(!result.output.includes('EISDIR'));
});

for (const phase of ['runner-key', 'open', 'teardown']) {
  test(`parent times out a blocked ${phase} and keeps scrubbed progress`, () => {
    const result = checkPreflight(`${phase}-hang`);
    assert.equal(result.status, 124);
    const started = `Touch watchdog ${phase} started.`;
    const deadline = `Touch watchdog ${phase} timed out.`;
    assert.ok(result.output.includes(started));
    assert.ok(result.output.includes(deadline));
    assert.ok(result.progress.endsWith(started + '\n' + deadline + '\n'));
    assert.ok(!result.progress.includes(secret));
    assert.ok(!result.progress.includes(privatePath));
    assert.ok(result.driver.includes(secret));
    assert.ok(result.driver.includes(privatePath));
    assert.ok(!result.output.includes('handshake and teardown passed'));
  });
}

test('unexpected progress bytes never escape the private worker', () => {
  const result = checkPreflight('invalid-progress');
  assert.equal(result.status, 1);
  assert.ok(result.output.includes('Touch watchdog open invalid progress.'));
  assert.ok(!result.progress.includes(secret));
});

test('the last phase survives an uncatchable loss of the supervisor', () => {
  const result = checkPreflight('outer-kill');
  assert.equal(result.status, 137);
  assert.ok(result.output.includes('Touch watchdog open started.'));
  assert.ok(result.progress.endsWith('Touch watchdog open started.\n'));
  assert.ok(!result.output.includes('handshake and teardown passed'));
});
