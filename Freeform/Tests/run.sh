#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
swiftc -module-cache-path "$scratch/cache" -warnings-as-errors -swift-version 5 \
  -D CAMERA_STORE_TESTS FreeformViewport.swift CameraStore.swift Tests/{Check,Store}.swift -o "$scratch/check"
status=0
"$scratch/check" "$scratch" --stop || status=$?
test "$status" = 71
"$scratch/check" "$scratch"
swiftc -module-cache-path "$scratch/cache" -warnings-as-errors -typecheck FreeformViewport.swift CameraStore.swift
swiftc -frontend -parse -target arm64-apple-ios17.0 FreeformViewport.swift CameraStore.swift
