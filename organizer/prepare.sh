#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
: "${EXACT_VERSION:?Set the intended marketing version}"
: "${EXACT_BUILD_NUMBER:?Set a numeric build}"
exact=$(cd "$EXACT_ROOT" && pwd -P)
[[ $(git -C "$exact" rev-parse HEAD) == 26396c4acb2ac22328b0f72f84af28f460e73c75 ]]
[[ $(uname -s) == Darwin && $(bun --version) == 1.4.2 ]]
command -v xcodegen >/dev/null
work=$(mktemp -d "${TMPDIR:-/tmp}/folio-organizer.XXXXXXXX")
work=$(cd "$work" && pwd -P)
stage="$work/source"
mkdir -p "$stage/modules/apple" "$stage/assets"
cp app.contract app.ts toolbar.contract app.json "$stage/"
cp assets/folio-app-icon.png "$stage/assets/"
cp modules/apple/{FolioInk,InkNotebook,InkPages}.swift Storage/Sources/FolioStorage/PageStore.swift "$stage/modules/apple/"
bash scripts/stage-viewport.sh "$stage"
export EXACT_ROOT="$exact" EXACT_APP_DIR="$stage" EXACT_FEEDBACK=0
export HERMES_LEAN_SYS_MIRROR=https://github.com/expo/ibex2/releases/download
echo "Private work directory: $work"
(
  cd "$stage"
  bun "$exact/host/apple/build.mjs" --device --unsigned --distribution --embed --json "$stage"
) | tee "$work/embed.log"
embed=$(python3 - "$work/embed.log" <<'PY'
import json
import sys
from pathlib import Path

paths = set()
for line in Path(sys.argv[1]).read_text().splitlines():
    try:
        result = json.loads(line)
    except ValueError:
        continue
    if isinstance(result, dict) and result.get("path") and result.get("trust") == "production":
        paths.add(result["path"])
if len(paths) != 1:
    sys.exit("Expected one production embed path in the builder report")
print(paths.pop())
PY
)
python3 -B organizer/project.py "$embed" "$exact" "$work/project" "$EXACT_VERSION" "$EXACT_BUILD_NUMBER"
cd "$work/project"
xcodegen generate --spec project.json
echo "Open $PWD/Folio.xcodeproj"
