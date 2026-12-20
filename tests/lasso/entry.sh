#!/usr/bin/env bash
# Run from check-mount.sh against the existing pinned Exact Linux build.
set -euo pipefail
export PROBE="$1" PLAN="$1/folio.plan" EXACT_FEEDBACK=0
export BUN="$(command -v bun)"
test "$(bun --version)" = 1.4.2
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
compiler="$CARGO_TARGET_DIR/debug/contract"
"$compiler" build app.contract --json --errors-only -o "$PLAN"
sha256sum "$PLAN"
build="$CARGO_TARGET_DIR/debug/build"
args=()
for dep in "$build"/*/*/out; do args+=("-L" "dependency=$dep"); done
for name in exact_runner exact_plan exact_kernel serde_json; do
    lib=("$build"/*/*/out/lib"$name"-*.rlib)
    # serde_json can have separate build and runtime feature sets. This
    # test uses it only to encode its own pipe messages.
    [[ -f ${lib[0]} && ( ${#lib[@]} == 1 || $name == serde_json ) ]] || { echo "Use a clean pinned Exact build for $name"; exit 1; }
    args+=(--extern "$name=${lib[0]}")
done
rustc --test --edition 2024 tests/lasso/entry.rs "${args[@]}" -o "$PROBE/pointer"
for layout in landscape portrait; do
    export LAYOUT="$layout" BOOK="$PROBE/$layout-book"
    "$PROBE/pointer" --nocapture
    "$PROBE/source" reopen "$BOOK"
done
