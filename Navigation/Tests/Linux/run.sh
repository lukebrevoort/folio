#!/usr/bin/env bash
# Use a fresh output directory. Nothing is written in the app checkout.
set -euo pipefail
cd "$(dirname "$0")/../../.."
root=$PWD
: "${EXACT_ROOT:?Use the pinned Exact checkout and cached JS compiler}"
: "${CHROME:?Supply the Chromium executable}"
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test -z "$(git -C "$EXACT_ROOT" status --porcelain)"
test "$(bun --version)" = 1.4.2
base=${1:-${TMPDIR:-/tmp}}
out=$(mktemp -d "$base/folio-navigation.XXXXXXXX")
out=$(cd "$out" && pwd -P)
echo "Linux synthetic navigation output $out"
git rev-parse HEAD HEAD^{tree} > "$out/revision"
git diff --quiet HEAD || { echo 'Use the committed app revision.' >&2; exit 1; }
sha256sum app.ts lasso.ts Library/{NotebookOrganization.swift,FilingVisit.swift,fileNotebook.ts} app.json tests/lasso/{LinuxHost,Marks}.swift *.contract modules/apple/*.swift Navigation/*.swift Viewport/*.swift \
  Storage/Sources/FolioStorage/PageStore.swift Navigation/Tests/Linux/* > "$out/sources.sha256"
export EXACT_APP_DIR="$out/src"
mkdir -p "$EXACT_APP_DIR/modules/web" "$EXACT_APP_DIR/assets" "$EXACT_APP_DIR/Library"
cp Library/fileNotebook.ts "$EXACT_APP_DIR/Library/"
cp app.contract app.json app.ts lasso.ts lasso.contract toolbar.contract saved-library.contract "$EXACT_APP_DIR/"
cp assets/folio-app-icon.png "$EXACT_APP_DIR/assets/"
cp Navigation/Tests/Linux/module.js "$EXACT_APP_DIR/modules/web/index.js"
(
  cd "$EXACT_ROOT"
  bun host/web-js/build.mjs folio --out "$out/site" --render js
) > "$out/compile.log" 2>&1 || { cat "$out/compile.log"; exit 1; }
"$EXACT_ROOT/node_modules/.bin/tsc" --noEmit --allowImportingTsExtensions --strict --skipLibCheck --moduleResolution bundler --module esnext --target esnext "$EXACT_APP_DIR/app.ts"
for mode in -Onone -O; do
  echo "Linux fixture $mode"
  bash Navigation/Tests/Linux/compile.sh "$out/bin$mode" "$mode"
  node "$root/Navigation/Tests/Linux/replay.mjs" "$out/site" "$out/bin$mode/connected" "$out/run$mode" | tee "$out/check$mode.log"
  node "$root/Navigation/Tests/Linux/replay.mjs" "$out/site" "$out/bin$mode/connected" "$out/combined$mode" combined | tee "$out/joined$mode.log"
  bash Navigation/Tests/Linux/compile.sh "$out/sim-bin$mode" "$mode" simulator-policy
  node "$root/Navigation/Tests/Linux/replay.mjs" "$out/site" "$out/sim-bin$mode/connected" "$out/sim$mode" simulator-policy | tee "$out/finger$mode.log"
done
(cd "$out"; sha256sum src/*.contract src/*.ts src/Library/fileNotebook.ts run-*/*.png run-*/synthetic.json combined-*/*.png combined-*/synthetic.json sim-*/*.png sim-*/synthetic.json check-*.log joined-*.log finger-*.log > checksums.sha256)
