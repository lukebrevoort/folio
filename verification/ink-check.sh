#!/usr/bin/env bash
set -euo pipefail

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
store=Storage/Sources/FolioStorage/PageStore.swift
if [[ $(uname -s) == Linux ]]; then
  sed 's/^import Darwin$/import Glibc/' "$store" > "$scratch/PageStore.swift"
  store="$scratch/PageStore.swift"
fi

swiftc -swift-version 5 -warnings-as-errors -module-cache-path "$scratch/modules" "$store" \
  modules/apple/InkPages.swift modules/apple/InkNotebook.swift tests/ink/InkPagesCheck.swift \
  -o "$scratch/ink-check"
"$scratch/ink-check"
