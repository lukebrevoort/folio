#!/usr/bin/env bash
# Requires the same clean Exact revision and pinned compiler as the primary app.
set -euo pipefail
cd "$(dirname "$0")/../../.."
: "${EXACT_ROOT:?Supply the pinned Exact checkout}"
: "${CARGO_TARGET_DIR:?Supply a dedicated scratch directory for the Linux painter}"
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test -z "$(git -C "$EXACT_ROOT" status --porcelain)"
test "$(bun --version)" = 1.4.2
export OUT="$(mktemp -d)" BOOK
export PLAN="$OUT/folio.plan" WRITER="$OUT/writer/connected"
BOOK="$OUT/notebook"
echo "Folio synthetic PDF entry $OUT"
git rev-parse HEAD HEAD^{tree} > "$OUT/revision"
mkdir "$BOOK"
touch "$BOOK/.synthetic-test" "$BOOK/cancel"
python3 -B -c 'import sys; from pathlib import Path; sys.path.insert(0, "PDF/Tests"); from fixture import lecture; lecture(Path(sys.argv[1]),"Synthetic geometry")' "$BOOK/fixture.pdf"
compiler=${CONTRACT:-"$EXACT_ROOT/target/debug/contract"}
"$compiler" build app.contract --json --errors-only -o "$PLAN"
sha256sum "$PLAN"
bash PDF/Integration/Tests/compile.sh "$OUT/writer"
(cd "$EXACT_ROOT"; cargo +1.100.1 build --locked -p exact-painted -p exact-runner -p exact-plan -p exact-kernel)
build="$CARGO_TARGET_DIR/debug/build"
args=()
for dep in "$build"/*/*/out; do args+=("-L" "dependency=$dep"); done
for name in exact_painted exact_runner exact_plan exact_kernel serde_json; do
    lib=("$build"/*/*/out/lib"$name"-*.rlib)
    [[ -f ${lib[0]} && ( ${#lib[@]} == 1 || $name == serde_json ) ]] || { echo "Use a fresh pinned build for $name"; exit 1; }
    args+=(--extern "$name=${lib[0]}")
done
rustc +1.100.1 --test --edition 2024 PDF/Integration/Tests/entry.rs "${args[@]}" -o "$OUT/entry"
RUST_MIN_STACK=16777216 "$OUT/entry" --nocapture
(cd "$OUT"; sha256sum *.png > screenshots.sha256)
