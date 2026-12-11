#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
exact=$(cd -- "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout.}" && pwd -P)
stage="$root/.exact/folio-ios"
test "$(uname -s)" = Darwin
test "$(git -C "$exact" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
: "${EXACT_SIM:?Select a disposable iPad Simulator.}"

mode=${1:-fixture}
case "$mode" in
  fixture) touch=agent; strokes=2 ;;
  --live) touch=platform; strokes=1 ;;
  *) printf '%s\n' 'Usage: bash scripts/check-ipad-reopen.sh [--live]' >&2; exit 2 ;;
esac

scratch=$(mktemp -d)
finish() {
  status=$?
  trap - EXIT
  if [[ ${FOLIO_CI_LOGS:-0} == 1 ]]; then
    for file in first.log fixture.log reopen.log; do
      if [[ -s "$scratch/$file" ]]; then
        printf '\n--- %s ---\n' "$file"
        cat -- "$scratch/$file" || true
      fi
    done
  fi
  rm -rf -- "$scratch"
  exit "$status"
}
trap finish EXIT
bundle=$(jq -er '.id | select(. == "com.lukebrevoort.folio" or . == "com.lukebrevoort.folio.syntheticdemo")' "$stage/app.json")
store="folio-reopen-$(basename "$scratch")"
drive=(bun "$exact/scripts/agent.mjs" ios --app "$stage")
cd -- "$stage"
export EXACT_ROOT="$exact" EXACT_APP_DIR="$stage" EXACT_FEEDBACK=0
unset EXACT_AGENT_STORAGE_FRESH SIMCTL_CHILD_EXACT_AGENT_STORAGE_FRESH

first=(
  'clock data' 'clock until state writing.canvasMounted == true within 5000'
  'tap new-page' 'clock data' 'clock until state activeTitle == "Page 2" within 5000'
  'tap pages' 'tap "Page 1"' 'clock data' 'clock until state activeTitle == "Page 1" within 5000'
  'clock until state writing.canvasMounted == true within 5000'
)
if [[ $mode == --live ]]; then
  first+=(
    'tap pen-favorite-1e52ad' 'clock data'
    'clock until state writing.tool.color == "#1e52ad" within 5000'
    'tap pen-preset-bold' 'clock data'
    'clock until state writing.tool.width == 6.2 within 5000'
    'tap folio-ink drag 125 45 from 100 120 over 240' 'clock data'
    'clock until state writing.visibleStrokeCount == 1 within 5000'
    'clock until state writing.dirty == false within 5000'
  )
fi
if ! "${drive[@]}" --json --touch "$touch" --storage "$store" --reset-storage \
    "${first[@]}" 'state writing' > "$scratch/first.jsonl" 2> "$scratch/first.log"; then
  if grep -Fq 'the touch runner did not start (no hello in 30 s)' "$scratch/first.log"; then
    printf '%s\n' 'Platform touch did not start within 30 seconds.' >&2
  else
    printf '%s\n' 'First launch failed before the final writing-state snapshot.' >&2
  fi
  exit 1
fi
jq -es --arg mode "$mode" '
  [.[] | objects | select(has("canvasMounted"))] | last
  | .ready == true and .canvasMounted == true and (.pages | length) == 2
    and .active == .pages[0].id
    and (if $mode == "--live" then
      .visibleStrokeCount == 1 and .dirty == false and .failed == false
      and .tool.color == "#1e52ad" and .tool.width == 6.2
    else .visibleStrokeCount == 0 end)
' "$scratch/first.jsonl" >/dev/null

container=$(xcrun simctl get_app_container "$EXACT_SIM" "$bundle" data)
data="$container/Library/Caches/exact/$bundle/agent/$store/data"
if [[ $mode == --live ]]; then
  printf '%s\n' 'First launch drew and saved one native Simulator stroke with the selected tool.'
else
  printf '%s\n' 'First launch mounted a blank canvas and selected Page 1 of two.'
  # Seed only in fixture mode, after the first process has exited.
  if ! xcrun swiftc -swift-version 5 -warnings-as-errors \
      "$root/Storage/Sources/FolioStorage/PageStore.swift" "$root/modules/apple/InkPages.swift" \
      "$root/modules/apple/InkNotebook.swift" "$root/tests/ink/InkPagesCheck.swift" \
      -o "$scratch/ink-check" > "$scratch/fixture.log" 2>&1; then
    printf '%s\n' 'Could not build the PencilKit archive fixture.' >&2
    exit 1
  fi
  if ! "$scratch/ink-check" --seed-reopen "$data" >> "$scratch/fixture.log" 2>&1; then
    printf '%s\n' 'Could not seed the retained notebook through PageStore.' >&2
    exit 1
  fi
  printf '%s\n' 'Seeded the retained notebook with an editable two-stroke PencilKit fixture.'
fi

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
jq -ers --argjson strokes "$strokes" --slurpfile disk "$scratch/before.json" '
  [.[] | objects | select(has("canvasMounted"))] | last as $state
  | if $state == null then error("Relaunch did not report writing state.")
    elif $state.ready != true or $state.active != $disk[0].active
      then error("Relaunch did not restore the persisted active page through the bridge.")
    elif $state.canvasMounted != true
      then error("Relaunch restored the persisted active page but its canvas did not attach.")
    elif $state.visibleStrokeCount != $strokes or $state.tool.color != "#1e52ad" or $state.tool.width != 6.2
      then error("Relaunch mounted a canvas but did not restore the expected strokes and tool settings.")
    else "Reopened the same mounted page with \($strokes) visible stroke(s) and the selected tool."
    end
' "$scratch/reopen.jsonl"
exit "$reopen_status"
