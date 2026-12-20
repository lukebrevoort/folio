#!/usr/bin/env bash
# One disposable Linux catalog. All asset requests are fulfilled inside Playwright.
set -euo pipefail
umask 077
test "$#" = 1 && test "$(uname)" = Linux && test "$(id -u)" != 0 || exit 2
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES
export GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1
here=$(cd "$(dirname "$0")" && pwd -P)
root=$(cd "$here/../.." && pwd -P)
exact=$(cd "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}" && pwd -P)
test "$(git -C "$exact" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test -z "$(git -C "$exact" status --porcelain)"
test "$(bun --version)" = 1.4.2
catalog=7399ad28f86a2a17f1fa6448c1bb2f0650a5768c
if [[ $(git -C "$1" rev-parse HEAD) != "$catalog" ]]; then
  echo "Expected public catalog $catalog" >&2
  exit 1
fi
retry=114ca508ce8892bf12a798ab788355d1d685d205
pen=89dad09c092b8c513329b731e81ea1c8f1b98a39
tree=$(git -C "$root" merge-tree --write-tree "$retry" "$pen")
test "$tree" = ee891e1942839f27f9fcaceac49819e7741567b6
echo "Draft composition $tree"
frames=
if [[ -n ${FOLIO_SMOKE_FRAMES:-} ]]; then
  mkdir -- "$FOLIO_SMOKE_FRAMES"
  frames=$(cd "$FOLIO_SMOKE_FRAMES" && pwd -P)
fi
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/app"
git -C "$root" archive "$tree" tests/pen-writer toolbar.contract verification/catalog-retry | tar -x -C "$stage"
git init -q "$stage/catalog"
git -C "$stage/catalog" fetch -q --depth=1 --no-tags "$(cd "$1" && pwd -P)" "$catalog"
cd "$stage/catalog"
git checkout -q --detach "$catalog"
git apply --index --whitespace=error "$stage/verification/catalog-retry/page-two.patch"
test "$(git write-tree)" = ccb86a8f21b799b44855e002ee7d6faac62aa2ad
# Linux flat module used by the staged catalog receiver. Keep the receiver host intact.
receiver=tests/catalog-route/receiver
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$stage/PageStore.swift"
common=(swiftc -j 1 -swift-version 5 -warnings-as-errors -whole-module-optimization -parse-as-library
        -module-cache-path "$stage/cache" "$stage/PageStore.swift"
        FolioLibrary/Sources/FolioLibrary/{LibraryStore,LibraryPlacement}.swift
        NotebookPages/Sources/NotebookPages/NotebookPages.swift)
"${common[@]}" -D STAGED_CATALOG -module-name ExactAppModules \
    NotebookPages/Sources/NotebookPages/CatalogReceiver.swift NotebookPages/Apple/Catalog{Adapter,Module}.swift \
    "$receiver/Host.swift" -o "$stage/receiver"
"${common[@]}" "$here/Seed.swift" -o "$stage/seed"

export EXACT_APP_DIR="$stage/app" BUN_RUNTIME_TRANSPILER_CACHE_PATH=0
export EXACT_WEB_COMPILER="$exact/target/debug/exact-web-js"
suite="$stage/tests/pen-writer"
cp "$stage/toolbar.contract" app.json library.contract pages-organizer.contract "$stage/app/"
mkdir "$stage/app/assets"
cp assets/folio-app-icon.png "$stage/app/assets/"
# Narrow the catalog source map to its three original keys. Add the pen keys in the adapter.
sed -e "s/export const sources: Sources/export const sources: Pick<Sources, 'writingState' | 'route' | 'write'>/" \
    -e '/^export const answer:/d' app.ts > "$stage/app/bridge.ts"
cp "$suite/app.contract" "$stage/app/pen.contract"
# In the scratch entry only, substitute the pen surface after confirmed selection.
sed '1i use PenWriter from "./pen.contract"
     /text "Opening Library…"/a\        else if shown.ready and session != ""\n          PenWriter()
    ' app.contract > "$stage/app/app.contract"
sed 's/__PORT__/8941/g; /import { answer/d; /^export const answer/d' tests/catalog-route/host.ts > "$stage/app/app.ts"
cat "$here/bind.ts.inc" >> "$stage/app/app.ts"
sed -n '/^  async sheet/,/^};/p' "$suite/app.ts" >> "$stage/app/app.ts"
(
  cd "$exact"
  "$exact/target/debug/contract" build "$EXACT_APP_DIR/app.contract" --json --errors-only -o "$stage/fixture.plan"
  test -s "$stage/fixture.plan"
  EXACT_UPDATE_TRUST=development EXACT_WEB_TYPES=private bun host/web-js/build.mjs app --out "$stage/web" --render none
)
python3 -IB "$here/check.py" "$stage"
if [[ -n "$frames" ]]; then cp "$stage"/*.png "$frames/"; fi
