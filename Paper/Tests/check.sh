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
for mode in -Onone -O; do
  "${SWIFTC:-swiftc}" -swift-version 5 -warnings-as-errors "$mode" -module-cache-path "$scratch/modules" \
    "$store" modules/apple/{InkPages,InkNotebook}.swift Navigation/*.swift Viewport/*.swift Library/{NotebookOrganization,FilingVisit}.swift \
    Paper/*.swift Paper/Tests/Check.swift -o "$scratch/check"
  echo "$mode"
  "$scratch/check" write "$scratch/$mode"
  "$scratch/check" reopen "$scratch/$mode"
done
