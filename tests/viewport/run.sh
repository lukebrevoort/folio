#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
bash scripts/check-exact.sh
bash Viewport/Writer/Tests/run.sh
bun test tests/viewport/bridge.test.mjs
bash scripts/stage-viewport.sh "$scratch"
cp app.json app.contract app.ts toolbar.contract "$scratch/"
cp modules/apple/{FolioInk,InkNotebook,InkPages}.swift Storage/Sources/FolioStorage/PageStore.swift "$scratch/modules/apple/"
"$EXACT_ROOT/target/debug/contract" build "$scratch/app.contract" --json --errors-only -o "$scratch/folio.plan"
test -s "$scratch/folio.plan"
sources="$scratch/modules/apple"
swiftc -frontend -parse -target arm64-apple-ios17.0 "$sources"/*.swift
if [[ $(uname -s) == Linux ]]; then
  sed 's/^import Darwin/import Glibc/' "$sources/PageStore.swift" > "$scratch/linux.swift"
  mv "$scratch/linux.swift" "$sources/PageStore.swift"
fi
for fixture in tests/ink/InkPagesCheck.swift tests/viewport/TurnCheck.swift tests/viewport/StaleTurnCheck.swift; do
  swiftc -module-cache-path "$scratch/cache" -swift-version 5 -warnings-as-errors \
    "$sources/"{PageStore,InkNotebook,InkPages,InkNavigation,PageSwipe,PaperViewport,WriterViewport}.swift \
    "$fixture" -o "$scratch/check"
  "$scratch/check"
done

# Exercise both consumers of the index commit without staging paper in the app.
swiftc -module-cache-path "$scratch/cache" -swift-version 5 -warnings-as-errors \
  "$sources/"{PageStore,InkNotebook,InkPages,InkNavigation,PageSwipe,PaperViewport,WriterViewport}.swift \
  Paper/{PagePaper,Paper}.swift tests/viewport/SelectionCheck.swift -o "$scratch/selection"
"$scratch/selection"
