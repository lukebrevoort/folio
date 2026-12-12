#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
source=Storage/Sources/FolioStorage/PageStore.swift
if [[ $(uname -s) == Linux ]]; then
  sed 's/^import Darwin$/import Glibc/' "$source" > "$scratch/PageStore.swift"
  source="$scratch/PageStore.swift"
fi
swiftc -swift-version 5 -warnings-as-errors "$source" modules/apple/{InkPages,InkNotebook}.swift \
  tests/writer-pages/OrganizerCheck.swift -o "$scratch/check"
"$scratch/check" "$@"
swiftc -frontend -parse -target arm64-apple-ios17.0 modules/apple/FolioInk.swift
