#!/usr/bin/env bash
# Use the workspace's pinned Rust toolchain to run only the Linux host libraries.
set -euo pipefail
d=$1
(
  cd "$EXACT_ROOT"
  cargo +1.100.1 build --offline --locked -j 2 --lib -p exact-apple -p contract -p exact-runner -p exact-kernel -p exact-js-value \
    --target-dir "$EXACT_ROOT/target" --message-format=json > "$d/build.jsonl"
)
libs="$EXACT_ROOT/target/debug"
deps=()
while IFS= read -r dir; do deps+=(-L "dependency=$dir"); done < <(
  python3 -I -B -c '
import json, os, sys
print("\n".join(sorted({os.path.dirname(path) for line in sys.stdin for path in json.loads(line).get("filenames", [])})))' < "$d/build.jsonl"
)
rustc +1.100.1 --edition 2024 -D warnings "$(dirname "$0")/project.rs" \
  "${deps[@]}" --extern "exact_apple=$libs/libexact_apple.rlib" --extern "contract=$libs/libcontract.rlib" --extern "exact_js_value=$libs/libexact_js_value.rlib" \
  --extern "exact_runner=$libs/libexact_runner.rlib" --extern "exact_kernel=$libs/libexact_kernel.rlib" -o "$d/project"
