import { appendFileSync, existsSync } from 'node:fs';
import { join } from 'node:path';

const evidence = process.argv[2];
const exact = process.env.EXACT_ROOT;
const record = (phase, outcome) => appendFileSync(evidence, `${phase} ${outcome}\n`, { mode: 0o600 });

let phase = 'compile';
try {
  const { openTouches, runnerKey } = await import(join(exact, 'host/apple/touches.mjs'));
  const key = runnerKey(false);
  if (key.device || key.sdk !== 'iphonesimulator' || !/^[a-f0-9]{16}$/.test(key.key)) {
    throw Error('Expected the pinned Exact Simulator runner cache key');
  }
  const app = join(exact, 'target/touch-runner', key.key, 'ExactTouches-Runner.app');
  if (!existsSync(join(app, 'XCTRunner')) ||
      !existsSync(join(app, 'PlugIns/ExactTouches.xctest/ExactTouches'))) {
    record('compile', 'unavailable');
    process.exit(3);
  }
  record('compile', 'cached');

  phase = 'setup';
  record('setup', 'started');
  const runner = await openTouches({
    udid: process.env.EXACT_SIM,
    appId: 'com.lukebrevoort.folio',
    foldable: false,
  });
  // At the pinned Exact SHA an open session has completed the hello exchange.
  // Enter teardown before writing evidence so recording errors still end the session.
  phase = 'teardown';
  try {
    record('setup', 'completed');
    record('handshake', 'completed');
    record('teardown', 'started');
  } finally {
    const teardownError = await runner.end();
    if (teardownError !== null) throw teardownError ?? Error('Missing teardown result');
  }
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
