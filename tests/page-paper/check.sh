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

# Keep the shared writer untouched. Exercise the exact proposed edits in a
# private copy of the production entry, using the same source staging paths.
mkdir -p "$scratch/app/tests/page-paper"
git archive HEAD | tar -x -C "$scratch/app"
cp -R Paper "$scratch/app/"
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
