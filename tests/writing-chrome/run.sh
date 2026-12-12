#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "$0")/../.."
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
export EXACT_ROOT=$(cd "$EXACT_ROOT" && pwd -P)
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test -z "$(git -C "$EXACT_ROOT" status --porcelain)"
test "$(bun --version)" = 1.4.2
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
(
  cd "$EXACT_ROOT"
  cargo +1.100.1 build --locked --lib -p contract -p exact-runner -p exact-kernel \
    --target-dir "$EXACT_ROOT/target" --message-format=json > "$scratch/build.jsonl"
)
libs=$EXACT_ROOT/target/debug
deps=()
while IFS= read -r dir; do deps+=(-L "dependency=$dir"); done < <(
  bun -e '
    const dirs = new Set();
    for await (const line of console) {
      if (!line) continue;
      const event = JSON.parse(line);
      if (event.reason === "compiler-artifact")
        for (const file of event.filenames) dirs.add(file.slice(0, file.lastIndexOf("/")));
    }
    for (const dir of dirs) console.log(dir);
  ' < "$scratch/build.jsonl"
)
rustc +1.100.1 --edition 2024 --test tests/writing-chrome/check.rs \
  "${deps[@]}" --extern "contract=$libs/libcontract.rlib" \
  --extern "exact_runner=$libs/libexact_runner.rlib" --extern "exact_kernel=$libs/libexact_kernel.rlib" \
  -o "$scratch/check"
cp -R writing-chrome.contract toolbar.contract app.contract app.json app.ts modules Viewport "$scratch/"
python3 tests/writing-chrome/mount.py "$scratch"
(cd "$EXACT_ROOT" && cargo +1.100.1 run --quiet --locked -p contract --bin contract -- \
  build "$scratch/app.contract" --json --errors-only -o "$scratch/app.plan")
test -s "$scratch/app.plan"
EXACT_AGENT=1 EXACT_AGENT_PLATFORM=ios "$scratch/check" --nocapture
python3 tests/writing-chrome/preview.py "$scratch" "$@"
