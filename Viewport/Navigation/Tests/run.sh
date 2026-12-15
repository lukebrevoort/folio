#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
store=Storage/Sources/FolioStorage/PageStore.swift
if [[ $(uname -s) == Linux ]]; then
  sed 's/^import Darwin$/import Glibc/' "$store" > "$scratch/PageStore.swift"
  store="$scratch/PageStore.swift"
fi
for mode in -Onone -O; do
  echo "Notebook navigation $mode"
  swiftc -module-cache-path "${SWIFT_MODULE_CACHE:-$scratch/cache}" -swift-version 5 -warnings-as-errors "$mode" \
    "$store" modules/apple/InkPages.swift modules/apple/InkNotebook.swift Viewport/*.swift \
    Viewport/Navigation/NotebookNavigation.swift Viewport/Navigation/Tests/NavigationCheck.swift -o "$scratch/check"
  "$scratch/check" seed "$scratch/$mode"
  "$scratch/check" verify "$scratch/$mode"
done
