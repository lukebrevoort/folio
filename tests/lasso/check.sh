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
export CLANG_MODULE_CACHE_PATH="$scratch/clang"
for mode in -Onone -O; do
  "${SWIFTC:-swiftc}" -swift-version 5 -warnings-as-errors "$mode" -module-cache-path "$scratch/modules" \
    "$store" modules/apple/{InkPages,InkNotebook,LassoGeometry,InkLasso}.swift tests/lasso/{Marks,Check}.swift \
    -o "$scratch/lasso"
  echo "Lasso $mode"
  "$scratch/lasso" write "$scratch/book$mode"
  "$scratch/lasso" reopen "$scratch/book$mode"
done
