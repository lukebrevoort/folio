#!/usr/bin/env bash
# Same Linux prerequisites as check-drag.sh. All notebooks are disposable.
set -euo pipefail
cd "$(dirname "$0")/../.."
export TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/fit.XXXXXXXX")"
echo "Disposable Fit run $TMPDIR"
bash Library/Tests/run.sh --paper
builds=("$TMPDIR"/folio-library.*)
test "${#builds[@]}" = 1
build=${builds[0]}
python3 -B Paper/Tests/fit.py "$build/host/connected"
mkdir -p "$TMPDIR/compact/store"
touch "$TMPDIR/compact/store/.synthetic-test"
node Library/Tests/entry.mjs "$build/host/connected" "$build/organization" "$TMPDIR/compact" "$build/primary/site" '' paper-fit-compact
for kind in ordinary fixed after end; do
    out="$TMPDIR/$kind"
    mkdir -p "$out/store"
    touch "$out/store/.synthetic-test"
    python3 -B -c 'import sys; from pathlib import Path; sys.path.insert(0,"PDF/Tests"); from fixture import lecture; lecture(Path(sys.argv[1]),"Fit")' "$out/store/Lecture.pdf"
    args=("$build/host/connected" "$build/organization" "$out" "$build/primary/site" '')
    node Library/Tests/entry.mjs "${args[@]}" "paper-drag-$kind-seed"
    node Library/Tests/entry.mjs "${args[@]}" "paper-fit-$kind"
    node Library/Tests/entry.mjs "${args[@]}" "paper-fit-$kind-tray"
    if [[ $kind != ordinary ]]; then
        node Library/Tests/entry.mjs "${args[@]}" "paper-fit-$kind-rotated"
    fi
done
