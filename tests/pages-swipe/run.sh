#!/usr/bin/env bash
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/../.." && pwd -P)
suite="$root/tests/pages-swipe"
mode=${1:-check}
case "$mode" in check|serve) ;; *) echo 'usage: run.sh [check|serve]' >&2; exit 2 ;; esac
exact=$(cd "${EXACT_ROOT:?Set EXACT_ROOT to the prepared Exact checkout}" && pwd -P)
test "$(git -C "$exact" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test -z "$(git -C "$exact" status --porcelain)"
test "$(uname)" = Linux
test "$(id -u)" != 0
test "$(bun --version)" = 1.4.2
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
export EXACT_WEB_COMPILER="$exact/target/debug/exact-web-js"
export EXACT_APP_DIR="$stage/pages-exact"
export BUN_RUNTIME_TRANSPILER_CACHE_PATH=0
mkdir "$EXACT_APP_DIR"
cp "$root"/{app,toolbar}.contract "$suite"/app.{json,ts} "$EXACT_APP_DIR/"
(
  cd "$EXACT_APP_DIR"
  patch --batch --fuzz=0 -p1 < "$suite/writer.patch"
)
swiftc -j 1 -swift-version 5 -warnings-as-errors -module-cache-path "$stage/cache" \
  "$root/Viewport/PaperViewport.swift" "$root/Viewport/PageSwipe.swift" \
  "$suite/Adapter.swift" -o "$stage/preview"
(
  cd "$exact"
  target/debug/contract build "$EXACT_APP_DIR/app.contract" --json --errors-only -o "$stage/fixture.plan"
  test -s "$stage/fixture.plan"
  EXACT_UPDATE_TRUST=development EXACT_WEB_TYPES=private bun host/web-js/build.mjs pages-exact --out "$stage/web" --render none
)
# The lasso fixture's transport only forwards JSON to the staged executable on loopback.
server="$root/tests/lasso-preview/serve.py"
if [[ $mode == check ]]; then
  python3 -B "$suite/check.py" "$server" "$stage"
else
  python3 -B "$server" "$stage" 8921
fi
