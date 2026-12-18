#!/usr/bin/env bash
set -euo pipefail
umask 077
root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
suite="$root/tests/joint"
layout=baseline
if [[ ${1:-} == --reserved ]]; then
  layout=reserved
  shift
fi
mode=${1:-serve}
port=${2:-8931}
case "$mode" in serve|check) ;; *) echo "usage: $0 [--reserved] [serve|check] [port]" >&2; exit 2 ;; esac
[[ $port =~ ^[1-9][0-9]{3,4}$ ]] && (( port <= 65535 )) || exit 2
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
exact=$(cd "$EXACT_ROOT" && pwd -P)
test "$(git -C "$exact" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test -z "$(git -C "$exact" status --porcelain)"
test "$(uname)" = Linux
test "$(bun --version)" = 1.4.2
test "$(id -u)" != 0
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
export BUN_RUNTIME_TRANSPILER_CACHE_PATH=0
export EXACT_WEB_COMPILER="$exact/target/debug/exact-web-js"
export EXACT_APP_DIR="$stage/joint-exact"
mkdir -p "$EXACT_APP_DIR" "$stage/build"
cp "$root/toolbar.contract" "$suite"/app.{contract,json} "$EXACT_APP_DIR/"
if [[ $layout == reserved ]]; then
  patch --batch --fuzz=0 -d "$EXACT_APP_DIR" -p1 < "$suite/reserved.patch"
fi
sed "s/127\\.0\\.0\\.1:8916/127.0.0.1:$port/g" "$suite/app.ts" > "$EXACT_APP_DIR/app.ts"

# As in InkEditing/check.sh, only the disposable copy uses Linux imports.
sed 's/^import Darwin$/import Glibc/' "$root/Storage/Sources/FolioStorage/PageStore.swift" > "$stage/build/PageStore.swift"
cat "$root/InkEditing/InkEditor.swift" "$suite/Preview.swift" > "$stage/build/Editor.swift"
swiftc -j 1 -swift-version 5 -warnings-as-errors -O -whole-module-optimization \
  -module-cache-path "$stage/build/cache" "$stage/build/PageStore.swift" \
  "$root/Viewport/PageSwipe.swift" "$root/Viewport/PaperViewport.swift" "$root/InkEditing/PrecisionEraser.swift" "$stage/build/Editor.swift" -o "$stage/preview"
rm -rf -- "$stage/build"
(
  cd "$exact"
  "$exact/target/debug/contract" build "$EXACT_APP_DIR/app.contract" --json --errors-only -o "$stage/fixture.plan"
  test -s "$stage/fixture.plan"
  EXACT_UPDATE_TRUST=development EXACT_WEB_TYPES=private bun host/web-js/build.mjs joint-exact --out "$stage/web" --render none
)
if [[ $mode == check ]]; then
  python3 -B "$suite/check.py" "$stage" "$port" "$layout"
else
  python3 -B "$suite/serve.py" "$stage" "$port"
fi
