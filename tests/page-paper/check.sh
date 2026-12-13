#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
store=Storage/Sources/FolioStorage/PageStore.swift
if [[ $(uname -s) == Linux ]]; then
  sed 's/^import Darwin$/import Glibc/' "$store" > "$scratch/PageStore.swift"
  store="$scratch/PageStore.swift"
fi
swiftc -swift-version 5 -warnings-as-errors "$store" modules/apple/{InkNotebook,InkPages}.swift \
  Paper/{PagePaper,Paper}.swift tests/page-paper/Check.swift -o "$scratch/check"
"$scratch/check"
swiftc -swift-version 5 -warnings-as-errors Viewport/PaperViewport.swift Paper/Paper.swift \
  tests/page-paper/Placement.swift -o "$scratch/placement"
"$scratch/placement"

# Keep the shared writer untouched. Exercise the exact proposed edits in a
# private copy of the production entry, using the same source staging paths.
mkdir -p "$scratch/app/tests/page-paper"
git archive HEAD | tar -x -C "$scratch/app"
cp -R Paper "$scratch/app/"
cp tests/page-paper/Host.rs "$scratch/app/tests/page-paper/"
cp tests/page-paper/bridge.mjs "$scratch/app/tests/page-paper/bridge.test.mjs"
cp tests/page-paper/paper.test.contract "$scratch/app/tests/page-paper/"
cd "$scratch/app"
if ! grep -q 'use PagePaperMenu ' app.contract; then
  git apply Paper/writer.patch
fi
swiftc -frontend -parse -target arm64-apple-ios17.0 modules/apple/*.swift Paper/*.swift
bun test tests/page-paper/bridge.test.mjs
cp tests/page-paper/paper.test.contract tests/native/
bash scripts/check-exact.sh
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
rustc +1.100.1 --edition 2024 tests/page-paper/Host.rs \
  "${deps[@]}" --extern "contract=$libs/libcontract.rlib" \
  --extern "exact_runner=$libs/libexact_runner.rlib" --extern "exact_kernel=$libs/libexact_kernel.rlib" \
  -o "$scratch/menu"
"$scratch/menu"
