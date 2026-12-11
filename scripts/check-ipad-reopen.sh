#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
exact=$(cd -- "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout.}" && pwd -P)
stage="$root/.exact/folio-ios"
test "$(uname -s)" = Darwin
test "$(git -C "$exact" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
: "${EXACT_SIM:?Select a disposable iPad Simulator.}"

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
bundle=$(jq -er '.id | select(. == "com.lukebrevoort.folio" or . == "com.lukebrevoort.folio.syntheticdemo")' "$stage/app.json")
store="folio-reopen-$(basename "$scratch")"
drive=(bun "$exact/scripts/agent.mjs" ios --app "$stage")
cd -- "$stage"
export EXACT_ROOT="$exact" EXACT_APP_DIR="$stage" EXACT_FEEDBACK=0
unset EXACT_AGENT_STORAGE_FRESH SIMCTL_CHILD_EXACT_AGENT_STORAGE_FRESH

# Keep the existing platform-touch assertions. The standalone agent drive below
# supplies the second launch, so stop the authored fixture before its reload.
awk '
  $0 == "  reload" { reloads++; next }
  !reloads { print }
  END { if (reloads != 1) exit 1 }
' "$root/tests/native/ink.test.contract" > "$scratch/seed.test.contract"
# The CLI cleans up authored test stores. Retain the seeded store through
# Exact's test hook and pass the actual store name to the independent drive.
if ! bun - "$stage" "$scratch" "$store" > "$scratch/seed.log" 2>&1 <<'JS'
import { writeFileSync } from "node:fs";
const [app, scratch, storage] = process.argv.slice(2);
const { runTests } = await import(process.env.EXACT_ROOT + "/scripts/agent-test.mjs");
const result = await runTests({
  host: "ios",
  app,
  file: scratch + "/seed.test.contract",
  storage,
  touch: "platform",
  atEnd: async (_session, test) => ({ keep: test.failures.length === 0 }),
});
const retained = result.results[0]?.store;
if (result.passed !== 1 || result.failed !== 0 || retained !== storage + ".t0") process.exit(1);
writeFileSync(scratch + "/retained-store", retained);
JS
then
  printf '%s\n' 'Reopen probe stopped during the platform-touch seed launch.' >&2
  exit 1
fi
printf '%s\n' 'Platform-touch seed launch passed and retained its synthetic store.'
store=$(cat "$scratch/retained-store")
container=$(xcrun simctl get_app_container "$EXACT_SIM" "$bundle" data)
data="$container/Library/Caches/exact/$bundle/agent/$store/data"
snapshot() {
  python3 - "$data" <<'PY'
from hashlib import sha256
import json
from pathlib import Path
import plistlib
import sys

data = Path(sys.argv[1])
def read(path):
    return plistlib.loads(path.read_bytes())

try:
    index = read(data / "folio-notebook.plist")
    active = index["active"]
    pages = [read(data / "folio-pages" / f"{page}.folio-page") for page in index["order"]]
    if len(pages) != 2 or pages[0]["id"] != active or pages[0]["revision"] <= 0:
        raise ValueError("unexpected fixture layout")
    if not pages[0]["ink"] or pages[0]["ink"] == pages[1]["ink"]:
        raise ValueError("seed ink does not differ from blank page")
    print(json.dumps({
        "active": active,
        "pages": [(page["id"], page["revision"], sha256(page["ink"]).hexdigest()) for page in pages],
        "tool": index["tool"],
    }, sort_keys=True))
except (OSError, ValueError, KeyError, TypeError, plistlib.InvalidFileException):
    sys.exit("Expected persisted synthetic notebook and ink records were unreadable.")
PY
}
snapshot > "$scratch/before.json"

# The iOS driver terminates the running process when it launches. No reset here.
reopen_status=0
"${drive[@]}" --json --touch agent --storage "$store" \
  'clock data' 'state writing' \
  'clock until state writing.canvasMounted == true within 5000' 'state writing' \
  > "$scratch/reopen.jsonl" 2> "$scratch/reopen.log" || reopen_status=$?

snapshot > "$scratch/after.json"
if ! cmp -s "$scratch/before.json" "$scratch/after.json"; then
  printf '%s\n' 'Persisted page identity, revision, ink bytes, or tool settings changed across launches.' >&2
  exit 1
fi
printf '%s\n' 'Persisted pages, revisions, ink bytes, and tool settings match across launches.'
jq -es --slurpfile disk "$scratch/before.json" '
  [.[] | objects | select(has("canvasMounted"))] | last as $state
  | if $state == null then error("Relaunch did not report writing state.")
    elif $state.ready != true or $state.active != $disk[0].active
      then error("Relaunch did not restore the persisted active page through the bridge.")
    elif $state.canvasMounted != true
      then error("Relaunch restored the persisted active page but its canvas did not attach.")
    elif $state.visibleStrokeCount != 2 or $state.tool.color != "#1e52ad" or $state.tool.width != 6.2
      then error("Relaunch mounted a canvas but did not restore both strokes and tool settings.")
    else "Reopened the same mounted page with two visible strokes and the selected tool."
    end
' "$scratch/reopen.jsonl"
exit "$reopen_status"
