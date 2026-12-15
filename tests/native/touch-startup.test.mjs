import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const script = fileURLToPath(new URL('../../scripts/check-ipad-touch-startup.sh', import.meta.url));
const success = 'Touch runner handshake and teardown passed.\n';
const noCache = 'No reusable runner cache. Cold runner signing was refused.\n';

function checkPreflight(scenario) {
  const scratch = mkdtempSync(join(tmpdir(), 'folio-touch-startup-'));
  try {
    const bin = join(scratch, 'bin');
    const exact = join(scratch, 'exact');
    const trace = join(scratch, 'trace');
    mkdirSync(bin);
    mkdirSync(join(exact, 'host/apple'), { recursive: true });
    writeFileSync(trace, '');
    symlinkSync(process.execPath, join(bin, 'bun'));
    const commands = {
      uname: 'case "$1" in -s) echo Darwin;; -m) echo arm64;; *) exit 99;; esac',
      git: 'test "$3" = rev-parse && test "$4" = HEAD && echo 26396c4acb2ac22328b0f72f84af28f460e73c75',
      xcrun: `
case "$*" in
  '--sdk iphonesimulator --show-sdk-version') echo 27.1 ;;
  'simctl list devices booted --json')
    echo '{"devices":{"fixture":[{"udid":"folio-test-ipad","state":"Booted","name":"iPad Test"}]}}' ;;
  *) exit 99 ;;
esac`,
      codesign: 'echo unexpected-signing >> "$FOLIO_TOUCH_TRACE"; exit 99',
    };
    for (const [command, body] of Object.entries(commands)) {
      writeFileSync(join(bin, command), '#!/bin/bash\n' + body + '\n', { mode: 0o755 });
    }
    if (scenario !== 'missing-cache') {
      const app = join(exact, 'target/touch-runner/fixture-key/ExactTouches-Runner.app');
      const plugin = join(app, 'PlugIns/ExactTouches.xctest');
      mkdirSync(plugin, { recursive: true });
      writeFileSync(join(app, 'XCTRunner'), '');
      writeFileSync(join(plugin, 'ExactTouches'), '');
    }
    writeFileSync(join(exact, 'host/apple/touches.mjs'), `
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { appendFileSync } from 'node:fs';

export const runnerKey = () => ({ key: 'fixture-key' });
export async function openTouches(options) {
  assert.deepEqual(options, { udid: 'folio-test-ipad', appId: 'com.lukebrevoort.folio', foldable: false });
  appendFileSync(process.env.FOLIO_TOUCH_TRACE, 'open\\n');
  if (process.env.FOLIO_TOUCH_SCENARIO === 'timeout') throw new Error('no hello in 30 s');
  if (process.env.FOLIO_TOUCH_SCENARIO === 'cold-signing') execFileSync('codesign', []);
  return {
    async end() {
      appendFileSync(process.env.FOLIO_TOUCH_TRACE, 'end\\n');
      // Exact resolves to an Error when teardown fails.
      return process.env.FOLIO_TOUCH_SCENARIO === 'teardown-error' ? new Error('runner did not exit') : null;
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
        EXACT_SIM: 'folio-test-ipad',
        FOLIO_TOUCH_SCENARIO: scenario,
        FOLIO_TOUCH_TRACE: trace,
      },
    });
    if (result.error) throw result.error;
    return { status: result.status, stdout: result.stdout, stderr: result.stderr, trace: readFileSync(trace, 'utf8') };
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
}

const cases = [
  ['successful handshake and teardown', 'success', 0, success, '', 'open\nend\n'],
  ['returned teardown error', 'teardown-error', 1, '', 'Touch runner setup or teardown failed.\n', 'open\nend\n'],
  ['handshake timeout', 'timeout', 1, '', 'Touch runner did not greet within 30 seconds.\n', 'open\n'],
  ['missing runner cache', 'missing-cache', 3, '', noCache, ''],
  ['cold signing attempt', 'cold-signing', 1, '', noCache, 'open\n'],
];

for (const [name, scenario, status, stdout, stderr, trace] of cases) {
  test(name, () => {
    assert.deepEqual(checkPreflight(scenario), { status, stdout, stderr, trace });
  });
}
