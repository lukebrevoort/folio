import { spawnSync } from 'node:child_process';
import { appendFileSync, existsSync, realpathSync, writeSync } from 'node:fs';
import { join } from 'node:path';

const evidence = process.argv[2];
const progress = (name, state) => writeSync(3, `${name} ${state}\n`);
const begin = name => progress(name, 'started');
const done = name => progress(name, 'completed');
function read(command, args) {
  const result = spawnSync(command, args, { encoding: 'utf8' });
  if (result.error) throw result.error;
  if (result.status !== 0) throw Error(result.stderr || `${command} failed`);
  return result.stdout.trim();
}
const record = (phase, outcome) => appendFileSync(evidence, `${phase} ${outcome}\n`, { mode: 0o600 });

let phase = 'setup';
try {
  begin('host');
  if (read('uname', ['-sm']) !== 'Darwin arm64') {
    throw Error('Touch preflight requires an arm64 development Mac');
  }
  done('host');
  begin('source');
  const exact = realpathSync(process.env.EXACT_ROOT);
  process.env.EXACT_ROOT = exact;
  if (read('git', ['-C', exact, 'rev-parse', 'HEAD']) !== '26396c4acb2ac22328b0f72f84af28f460e73c75') {
    throw Error('Unexpected Exact checkout revision');
  }
  done('source');
  begin('sdk');
  if (read('xcrun', ['--sdk', 'iphonesimulator', '--show-sdk-version']) !== '27.1') {
    throw Error('Unexpected Simulator SDK');
  }
  done('sdk');
  begin('bun-version');
  if (read('bun', ['--version']) !== '1.4.2') throw Error('Unexpected Bun version');
  done('bun-version');
  begin('simulator');
  const devices = JSON.parse(read('xcrun', ['simctl', 'list', 'devices', 'booted', '--json']));
  const selected = Object.values(devices.devices).flat().filter(device =>
    device.udid === process.env.EXACT_SIM && device.state === 'Booted' && device.name.startsWith('iPad'));
  if (selected.length !== 1) throw Error('Expected one booted disposable iPad Simulator');
  done('simulator');

  phase = 'compile';
  begin('import');
  const { openTouches, runnerKey } = await import(join(exact, 'host/apple/touches.mjs'));
  done('import');
  begin('runner-key');
  const key = runnerKey(false);
  if (key.device || key.sdk !== 'iphonesimulator' || !/^[a-f0-9]{16}$/.test(key.key)) {
    throw Error('Expected the pinned Exact Simulator runner cache key');
  }
  const app = join(exact, 'target/touch-runner', key.key, 'ExactTouches-Runner.app');
  const cached = existsSync(join(app, 'XCTRunner')) &&
    existsSync(join(app, 'PlugIns/ExactTouches.xctest/ExactTouches'));
  done('runner-key');
  if (!cached) {
    record('compile', 'unavailable');
    process.exit(3);
  }
  record('compile', 'cached');

  phase = 'setup';
  record('setup', 'started');
  begin('open');
  const runner = await openTouches({
    udid: process.env.EXACT_SIM,
    appId: 'com.lukebrevoort.folio',
    foldable: false,
  });
  // At the pinned Exact SHA an open session has completed the hello exchange.
  // Enter teardown before writing evidence so recording errors still end the session.
  phase = 'teardown';
  try {
    done('open');
    begin('teardown');
    record('setup', 'completed');
    record('handshake', 'completed');
    record('teardown', 'started');
  } finally {
    const teardownError = await runner.end();
    if (teardownError !== null) throw teardownError ?? Error('Missing teardown result');
  }
  done('teardown');
  record('teardown', 'completed');
} catch (error) {
  process.exitCode = 1;
  // Keep the original exception even if recording a phase fails.
  console.error(error);
  try {
    // Only a known Exact error before a session opens identifies the hello boundary.
    const message = String(error?.message ?? error);
    if (phase === 'setup' &&
        /^the touch runner did not start \((?:no hello in 30 s|xcodebuild (?:exited|was ended by))\b/.test(message)) {
      phase = 'handshake';
      record('setup', 'completed');
    }
    record(phase, 'failed');
  } catch (phaseError) {
    console.error('Could not record touch preflight phase:', phaseError);
  }
}
