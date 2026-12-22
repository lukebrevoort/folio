#!/usr/bin/env bash
# Usage: bash Library/Tests/run.sh [matched-base-commit]
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${EXACT_ROOT:?Use the clean pinned Exact checkout with the JS compiler}"
: "${CHROME:?Set CHROME to the Chromium executable}"
test "$(uname -s)" = Linux
test "$(bun --version)" = 1.4.2
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test -z "$(git -C "$EXACT_ROOT" status --porcelain)"
test -z "$(git status --porcelain)"
out=$(mktemp -d "${TMPDIR:-/tmp}/folio-library.XXXXXXXX")
out=$(cd "$out" && pwd -P)
echo "Disposable Library run $out"
git rev-parse HEAD HEAD^{tree} > "$out/revision"
inputs=(app.contract app.ts app.json lasso.ts lasso.contract toolbar.contract saved-library.contract assets/folio-app-icon.png)
build() {
    local source=$out/$1/src
    mkdir -p "$source/modules/web" "$source/assets"
    for path in "${inputs[@]}"; do git show "$2:$path" > "$source/$path"; done
    cp Navigation/Tests/Linux/module.js "$source/modules/web/index.js"
    "${CONTRACT:-$EXACT_ROOT/target/debug/contract}" build "$source/app.contract" --json --errors-only -o "$out/$1/app.plan"
    (cd "$EXACT_ROOT"; EXACT_APP_DIR="$source" bun host/web-js/build.mjs folio --out "$out/$1/site" --render js)
    "$EXACT_ROOT/node_modules/.bin/tsc" --noEmit --allowImportingTsExtensions --strict --skipLibCheck \
        --moduleResolution bundler --module esnext --target esnext "$source/app.ts"
}
base=()
if [[ $# -gt 0 ]]; then
    ref=$(git rev-parse --verify "$1^{commit}")
    git diff --quiet "$ref" HEAD -- . ':(exclude)Library' ':(exclude)saved-library.contract'
    git rev-parse "$ref" "$ref^{tree}" > "$out/baseline"
    build before "$ref"
    base=("$out/before/site")
fi
build primary HEAD
bash PDF/Integration/Tests/compile.sh "$out/host"
swiftc -swift-version 5 -warnings-as-errors -O -module-cache-path "$out/host/cache" \
    Navigation/SavedShelf.swift Library/NotebookOrganization.swift Library/Tests/Check.swift -o "$out/organization"
mkdir "$out/store"
touch "$out/store/.synthetic-test"
python3 -B -c 'import sys; from pathlib import Path; sys.path.insert(0, "PDF/Tests"); from fixture import lecture; lecture(Path(sys.argv[1]), "Reference pages")' "$out/store/Lecture.pdf"
node Library/Tests/entry.mjs "$out/host/connected" "$out/organization" "$out" "$out/primary/site" "${base[@]}" | tee "$out/checks.log"
(cd "$out"; sha256sum *.png primary/app.plan checks.log revision > checksums.sha256)
