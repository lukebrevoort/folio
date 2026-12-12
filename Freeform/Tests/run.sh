#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
swiftc -module-cache-path "$scratch/cache" -warnings-as-errors -swift-version 5 \
  FreeformViewport.swift Tests/Check.swift -o "$scratch/check"
"$scratch/check" "$scratch"
swiftc -frontend -parse -target arm64-apple-ios17.0 FreeformViewport.swift
