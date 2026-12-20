#!/usr/bin/env bash
# Use the actual module, factory, gesture, queue and writer with synthetic
# Linux interfaces. No app source edits, retries, Apple tools or target SDK.
set -euo pipefail
cd "$(dirname "$0")/../../.."
test "$(uname -s)" = Linux
d=${1:?Supply a fresh output directory}
mode=${2:--Onone}
mkdir -p "$d"
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$d/PageStore.swift"
{
  echo 'import Foundation'
  sed -n '/^final class FolioInkModule:/,/^#else$/{ /^#else$/!p; }' modules/apple/FolioInk.swift
  cat Navigation/Tests/Linux/{Drain,Probe}.swift
} > "$d/FolioInk.swift"
swiftc -swift-version 5 -D NAVIGATION_TEST -j 1 -warnings-as-errors "$mode" -module-cache-path "$d/cache" \
  "$d/PageStore.swift" modules/apple/{InkPages,InkNotebook,InkLasso,LassoGeometry}.swift Viewport/{PageSwipe,PaperViewport}.swift \
  Navigation/*.swift tests/lasso/{Marks,LinuxHost}.swift Navigation/Tests/Linux/Host.swift "$d/FolioInk.swift" -o "$d/connected"
