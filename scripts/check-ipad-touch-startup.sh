#!/usr/bin/env bash
set -euo pipefail

if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
  printf '%s\n' 'Touch preflight requires an arm64 development Mac.' >&2
  exit 2
fi
EXACT_ROOT=$(cd -- "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout.}" && pwd -P)
export EXACT_ROOT
: "${EXACT_SIM:?Select the UUID of an already booted disposable iPad Simulator.}"
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test "$(xcrun --sdk iphonesimulator --show-sdk-version)" = 27.1
test "$(bun --version)" = 1.4.2
xcrun simctl list devices booted --json | jq -e --arg id "$EXACT_SIM" '
  [.devices[][] | select(.udid == $id and .state == "Booted" and (.name | startswith("iPad")))]
  | length == 1
' >/dev/null

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
# A cold Exact runner build invokes ad-hoc codesign. Refuse it even if
# the cache disappears between the existence check and runner startup.
cat > "$scratch/codesign" <<'SH'
#!/usr/bin/env bash
printf '%s\n' 'Folio touch preflight blocked a signing command.' >&2
exit 125
SH
chmod +x "$scratch/codesign"

status=0
PATH="$scratch:$PATH" bun - >"$scratch/probe.log" 2>&1 <<'JS' || status=$?
import { existsSync } from "node:fs";
import { join } from "node:path";
const exact = process.env.EXACT_ROOT;
const { openTouches, runnerKey } = await import(join(exact, "host/apple/touches.mjs"));
const app = join(exact, "target/touch-runner", runnerKey().key, "ExactTouches-Runner.app");
if (!existsSync(join(app, "XCTRunner")) ||
    !existsSync(join(app, "PlugIns/ExactTouches.xctest/ExactTouches"))) {
  process.exit(3);
}
const runner = await openTouches({
  udid: process.env.EXACT_SIM,
  appId: "com.lukebrevoort.folio",
  foldable: false,
});
const teardownError = await runner.end();
if (teardownError) throw teardownError;
JS

if [[ $status == 0 ]]; then
  printf '%s\n' 'Touch runner handshake and teardown passed.'
elif [[ $status == 3 ]] || grep -Fq 'Folio touch preflight blocked a signing command.' "$scratch/probe.log"; then
  printf '%s\n' 'No reusable runner cache. Cold runner signing was refused.' >&2
elif grep -Fq 'no hello in 30 s' "$scratch/probe.log"; then
  printf '%s\n' 'Touch runner did not greet within 30 seconds.' >&2
else
  printf '%s\n' 'Touch runner setup or teardown failed.' >&2
fi
exit "$status"
