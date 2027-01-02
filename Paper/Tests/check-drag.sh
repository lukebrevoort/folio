#!/usr/bin/env bash
# Run on Linux with Library/Tests/run.sh prerequisites. All output stays in scratch.
set -euo pipefail
cd "$(dirname "$0")/../.."
export TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/drag.XXXXXXXX")"
echo "Disposable Lasso run $TMPDIR"
bash Library/Tests/run.sh --paper
builds=("$TMPDIR"/folio-library.*)
test "${#builds[@]}" = 1
build=${builds[0]}
for mode in ordinary fixed after end; do
    out="$TMPDIR/$mode"
    mkdir -p "$out/store"
    touch "$out/store/.synthetic-test"
    python3 -B -c 'import sys; from pathlib import Path; sys.path.insert(0,"PDF/Tests"); from fixture import lecture; lecture(Path(sys.argv[1]), "Reference pages")' "$out/store/Lecture.pdf"
    for suffix in -seed '' -cold; do
        node Library/Tests/entry.mjs "$build/host/connected" "$build/organization" "$out" \
            "$build/primary/site" '' "paper-drag-$mode$suffix"
    done
done
out="$TMPDIR/readiness"
mkdir -p "$out/store"
touch "$out/store/.synthetic-test"
node Library/Tests/entry.mjs "$build/host/connected" "$build/organization" "$out" \
    "$build/primary/site" '' paper-lasso-ready
