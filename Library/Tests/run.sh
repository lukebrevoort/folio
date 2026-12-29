#!/usr/bin/env bash
# Usage: bash Library/Tests/run.sh [matched-base-commit | --mixed | --writable | --pages | --trash | --notebooks | --folders | --filing | --thumbnails | --paper | --export | --schedule]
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
mode=presentation
if [[ ${1:-} == --mixed ]]; then mode=mixed; shift; test "$#" = 0; fi
if [[ ${1:-} == --writable ]]; then mode=writable; shift; test "$#" = 0; fi
if [[ ${1:-} == --pages ]]; then mode=pages; shift; test "$#" = 0; fi
if [[ ${1:-} == --schedule ]]; then mode=schedule; shift; test "$#" = 0; fi
if [[ ${1:-} == --export ]]; then mode=export; shift; test "$#" = 0; fi
if [[ ${1:-} == --paper ]]; then mode=paper; shift; test "$#" = 0; fi
if [[ ${1:-} == --thumbnails ]]; then mode=thumbnails; shift; test "$#" = 0; fi
if [[ ${1:-} == --trash ]]; then mode=trash; shift; test "$#" = 0; fi
if [[ ${1:-} == --notebooks ]]; then mode=notebooks; shift; test "$#" = 0; fi
if [[ ${1:-} == --folders ]]; then mode=folders; shift; test "$#" = 0; fi
if [[ ${1:-} == --filing ]]; then mode=filing; shift; test "$#" = 0; fi
inputs=(app.contract app.ts app.json lasso.ts lasso.contract toolbar.contract saved-library.contract assets/folio-app-icon.png)
build() {
    local source=$out/$1/src
    mkdir -p "$source/modules/web" "$source/assets"
    for path in "${inputs[@]}"; do git show "$2:$path" > "$source/$path"; done
    if grep -q "Library/fileNotebook.ts" "$source/app.ts"; then
        mkdir -p "$source/Library"
        git show "$2:Library/fileNotebook.ts" > "$source/Library/fileNotebook.ts"
    fi
    if grep -q 'folio-thumbnail' "$source/app.json"; then
        cp Navigation/Tests/Linux/module.js "$source/modules/web/ink.js"
        if [[ "$mode" == mixed || "$mode" == writable || "$mode" == pages || "$mode" == schedule || "$mode" == export || "$mode" == paper || "$mode" == thumbnails ]]; then
            cp Thumbnails/Tests/module.js "$source/modules/web/previews.js"
            cp Paper/Tests/module.js "$source/modules/web/index.js"
        else
            cp Thumbnails/Tests/module.js "$source/modules/web/index.js"
        fi
    else
        cp Navigation/Tests/Linux/module.js "$source/modules/web/index.js"
    fi
    "${CONTRACT:-$EXACT_ROOT/target/debug/contract}" build "$source/app.contract" --json --errors-only -o "$out/$1/app.plan"
    (cd "$EXACT_ROOT"; EXACT_APP_DIR="$source" bun host/web-js/build.mjs folio --out "$out/$1/site" --render js)
    local types=("$source/app.ts")
    if [[ -f "$source/Library/fileNotebook.ts" ]]; then types+=("$source/Library/fileNotebook.ts"); fi
    "$EXACT_ROOT/node_modules/.bin/tsc" --noEmit --allowImportingTsExtensions --strict --skipLibCheck \
        --moduleResolution bundler --module esnext --target esnext "${types[@]}"
}
base=()
if [[ $# -gt 0 ]]; then
    ref=$(git rev-parse --verify "$1^{commit}")
    git merge-base --is-ancestor "$ref" HEAD
    # Compare the entries with the same assets and window fixture. A new
    # WritingState field makes mixing the old UI and new writer invalid.
    git diff --quiet "$ref" HEAD -- app.json lasso.ts lasso.contract toolbar.contract assets/folio-app-icon.png Navigation/Tests/Linux/module.js
    git rev-parse "$ref" "$ref^{tree}" > "$out/baseline"
    build before "$ref"
    mkdir -p "$out/before/owner"
    paper=()
    if git cat-file -e "$ref:Paper" 2>/dev/null; then paper=(Paper); fi
    git archive "$ref" -- Storage/Sources/FolioStorage/PageStore.swift modules/apple Navigation Viewport PDF Pages tests/lasso \
        Library/{NotebookOrganization,FilingVisit}.swift Thumbnails "${paper[@]}" |
        tar -x -C "$out/before/owner"
    (cd "$out/before/owner"; bash PDF/Integration/Tests/compile.sh "$out/before/host")
    base=("$out/before/site")
fi
build primary HEAD
optimization=${FOLIO_LIBRARY_SWIFT_MODE:--Onone}
case "$optimization" in -Onone|-O) ;; *) echo "Choose -Onone or -O" >&2; exit 1;; esac
echo "Swift writer $optimization"
bash PDF/Integration/Tests/compile.sh "$out/host" "$optimization"
swiftc -swift-version 5 -warnings-as-errors -O -module-cache-path "$out/host/cache" \
    Navigation/SavedShelf.swift Library/NotebookOrganization.swift Library/Tests/Check.swift -o "$out/organization"
mkdir "$out/store"
touch "$out/store/.synthetic-test"
python3 -B -c 'import sys; from pathlib import Path; sys.path.insert(0, "PDF/Tests"); from fixture import lecture; lecture(Path(sys.argv[1]), "Reference pages")' "$out/store/Lecture.pdf"
entry=(node Library/Tests/entry.mjs "$out/host/connected" "$out/organization" "$out" "$out/primary/site")
if [[ "$mode" == pages ]]; then
    for phase in pages pages-move pages-restore pages-cold; do
        "${entry[@]}" '' "$phase" | tee -a "$out/checks.log"
    done
    # Exercise the read-only recovery shelf in a separate synthetic store.
    mkdir "$out/recovery"
    cp -R "$out/store" "$out/recovery/store"
    python3 -B - "$out/recovery/store" <<'PYTHON'
import plistlib, sys, uuid
from pathlib import Path
root = Path(sys.argv[1])
catalog = root / 'folio-pdfs/library.plist'
index = plistlib.loads(catalog.read_bytes())
book, = index['notebooks']
assert (root / '.synthetic-test').is_file() and book['id'] == index['recent']
order = book['order']
index['intent'] = dict(book=book['id'], active=order[0], generation=str(uuid.uuid4()).upper(),
                       after=[order[0], *reversed(order[1:])], reservations=[])
catalog.write_bytes(plistlib.dumps(index, fmt=plistlib.FMT_BINARY))
(root / 'folio-notebooks' / book['id']).rename(root / 'withheld')
PYTHON
    (cd "$out"; find recovery/store -type f -exec sha256sum {} + > recovery.sha256)
    node Library/Tests/entry.mjs "$out/host/connected" "$out/organization" "$out/recovery" "$out/primary/site" '' pages-held | tee -a "$out/checks.log"
    (cd "$out"; sha256sum --quiet -c recovery.sha256; sha256sum pages-*.png pages.json primary/app.plan checks.log revision > checksums.sha256)
    exit 0
fi
if [[ "$mode" == trash ]]; then
    bun test Library/Tests/filing-bridge.test.mjs
    for phase in trash trash-cold; do
        "${entry[@]}" '' "$phase" | tee -a "$out/checks.log"
    done
    (cd "$out"; sha256sum trash-*.png books.json primary/app.plan checks.log revision > checksums.sha256)
    exit 0
fi
if [[ "$mode" == notebooks ]]; then
    bun test Library/Tests/filing-bridge.test.mjs
    for phase in notebooks notebooks-cold; do
        "${entry[@]}" '' "$phase" | tee -a "$out/checks.log"
    done
    (cd "$out"; sha256sum notebook-*.png books.json primary/app.plan checks.log revision > checksums.sha256)
    exit 0
fi
if [[ "$mode" == folders ]]; then
    bun test Library/Tests/filing-bridge.test.mjs
    for phase in folders folders-cold; do
        "${entry[@]}" '' "$phase" | tee -a "$out/checks.log"
    done
    exit 0
fi
if [[ "$mode" == schedule ]]; then
    python3 -B Thumbnails/Tests/workbook.py "$out/store/Lecture.pdf"
    for phase in seed time stress switch; do
        "${entry[@]}" '' "schedule-$phase" | tee -a "$out/checks.log"
    done
    mkdir -p "$out/ordinary/store"
    touch "$out/ordinary/store/.synthetic-test"
    node Library/Tests/entry.mjs "$out/host/connected" "$out/organization" "$out/ordinary" "$out/primary/site" '' schedule-paper | tee -a "$out/checks.log"
    (cd "$out"; sha256sum schedule-*.png ordinary/schedule-*.png primary/app.plan checks.log revision > checksums.sha256)
    exit 0
fi
if [[ "$mode" == mixed ]]; then
    for phase in seed unsaved after sheet-export end ink organize move export reopen neighbors; do
        "${entry[@]}" '' "mixed-$phase" | tee -a "$out/checks.log"
    done
    python3 -B PDF/Export/Tests/inspect_mixed.py "$out" | tee -a "$out/checks.log"
    python3 -B PDF/Export/Tests/links.py | tee -a "$out/checks.log"
    (cd "$out"; sha256sum mixed-{selected,full}.pdf primary/app.plan checks.log revision > checksums.sha256)
    exit 0
fi
if [[ "$mode" == writable ]]; then
    for phase in seed selected full unsaved reopen; do
        "${entry[@]}" '' "writable-$phase" | tee -a "$out/checks.log"
    done
    python3 -B PDF/Export/Tests/inspect_writable.py "$out" | tee -a "$out/checks.log"
    (cd "$out"; sha256sum writable-{selected,full}.pdf primary/app.plan checks.log revision > checksums.sha256)
    exit 0
fi
if [[ "$mode" == export ]]; then
    bun test PDF/Export/Tests/bridge.test.mjs
    for phase in seed file selected cold guards unsaved edit reopen; do
        "${entry[@]}" '' "export-$phase" | tee -a "$out/checks.log"
    done
    python3 -B PDF/Export/Tests/inspect_copy.py "$out" | tee -a "$out/checks.log"
    (cd "$out"; sha256sum export-*.png Selected-{1,2}.pdf Files/Annotated.pdf primary/app.plan checks.log revision > checksums.sha256)
    exit 0
fi
if [[ "$mode" == paper ]]; then
    bun test Paper/Tests/bridge.test.mjs
    "${entry[@]}" '' paper | tee "$out/checks.log"
    for phase in paper-next paper-cold paper-input; do
        "${entry[@]}" '' "$phase" | tee -a "$out/checks.log"
    done
    (cd "$out"; sha256sum paper-*.png primary/app.plan checks.log revision > checksums.sha256)
    exit 0
fi
if [[ "$mode" == thumbnails ]]; then
    "${entry[@]}" '' organizer | tee "$out/checks.log"
    "${entry[@]}" '' organizer-cold | tee -a "$out/checks.log"
    (cd "$out"; sha256sum organizer-*.png primary/app.plan checks.log revision > checksums.sha256)
    exit 0
fi
if [[ "$mode" == presentation ]]; then
    "${entry[@]}" "${base[@]}" | tee "$out/checks.log"
    (cd "$out"; sha256sum *.png primary/app.plan checks.log revision > checksums.sha256)
    exit 0
fi

bun test Library/Tests/filing-bridge.test.mjs
"${entry[@]}" '' seed | tee "$out/checks.log"
# Seed a second independent catalog with the same names. Give the first
# writer a real foreign request. No control seed or projection can stand in
# for the primary editor, fileNotebook receipt, or actual folder open.
mkdir -p "$out/peer/store"
touch "$out/peer/store/.synthetic-test"
cp "$out/store/Lecture.pdf" "$out/peer/store/"
node Library/Tests/entry.mjs "$out/host/connected" "$out/organization" "$out/peer" "$out/primary/site" '' seed | tee -a "$out/checks.log"
(cd "$out"; find peer/store -type f -exec sha256sum {} + > peer.sha256)
"${entry[@]}" '' live | tee -a "$out/checks.log"
sha256sum "$out/store/folio-library-layout.plist" > "$out/sidecar.sha256"
"${entry[@]}" '' live-cold | tee -a "$out/checks.log"
sha256sum -c "$out/sidecar.sha256" | tee -a "$out/checks.log"
(cd "$out"; sha256sum --quiet -c peer.sha256; test ! -e peer/store/folio-library-layout.plist)

# Exercise the owner directly on the second catalog, never on the live one.
swiftc -j 1 -swift-version 5 -warnings-as-errors "$optimization" -module-cache-path "$out/host/cache" \
    "$out/host/PageStore.swift" modules/apple/{InkPages,InkNotebook}.swift Viewport/{PageSwipe,PaperViewport}.swift \
    Navigation/*.swift PDF/*.swift PDF/Tests/TestReader.swift PDF/Rendering/*.swift PDF/Library/*.swift Pages/PageSelection.swift Paper/{NotebookPaper,PaperPattern}.swift \
    Library/{NotebookOrganization,FilingVisit}.swift Library/Tests/FilingCheck.swift -o "$out/filing"
for phase in seed cold; do
    "$out/filing" "$out/peer/store" "$phase" | tee -a "$out/checks.log"
done
printf 'bad synthetic metadata' > "$out/peer/store/folio-library-layout.plist"
node Library/Tests/entry.mjs "$out/host/connected" "$out/organization" "$out/peer" "$out/primary/site" '' unreadable | tee -a "$out/checks.log"
(cd "$out"; sha256sum --quiet -c peer.sha256 sidecar.sha256
    sha256sum *.png primary/app.plan checks.log revision > checksums.sha256)
