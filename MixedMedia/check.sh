#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
store=Storage/Sources/FolioStorage/PageStore.swift
if [[ $(uname -s) == Linux ]]; then
  sed 's/^import Darwin$/import Glibc/' "$store" > "$d/PageStore.swift"
  store="$d/PageStore.swift"
fi
swiftc "$@" -swift-version 5 -warnings-as-errors -module-cache-path "$d/cache" \
  "$store" MixedMedia/PageOverlay.swift MixedMedia/Tests/Check.swift -o "$d/check"
cd "$d"
./check seed
./check reopen
cmp original.bin ink/*.folio-page
echo "PASS complete page archive unchanged"
