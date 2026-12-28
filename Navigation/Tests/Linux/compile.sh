#!/usr/bin/env bash
# Use the actual module, factory, gesture, queue and writer with synthetic
# Linux interfaces. No app source edits, retries, Apple tools or target SDK.
set -euo pipefail
cd "$(dirname "$0")/../../.."
test "$(uname -s)" = Linux
d=${1:?Supply a fresh output directory}
mode=${2:--Onone}
branch=${3:-device-policy}
mkdir -p "$d"
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$d/PageStore.swift"
{
  echo 'import Foundation'
  # The Linux compiler cannot select targetEnvironment(simulator). Select
  # that exact branch in this disposable copy only. The built app has no
  # test flag, test command or alternate way to enable it.
  source=modules/apple/FolioInk.swift
  case "$branch" in
    simulator-policy)
      test "$(grep -c 'targetEnvironment(simulator)' "$source")" = 1
      grep -qx '        #if targetEnvironment(simulator)' "$source"
      sed 's/^        #if targetEnvironment(simulator)$/        #if true/' "$source" > "$d/simulator-policy.swift"
      source="$d/simulator-policy.swift" ;;
    device-policy) ;;
    *) exit 2 ;;
  esac
  sed -n '/^final class FolioInkModule:/,/^#else$/{ /^#else$/!p; }' "$source"
  cat Navigation/Tests/Linux/{Drain,Probe}.swift
} > "$d/FolioInk.swift"
swiftc -swift-version 5 -D NAVIGATION_TEST -j 1 -warnings-as-errors "$mode" -module-cache-path "$d/cache" \
  "$d/PageStore.swift" modules/apple/{InkPages,InkNotebook,InkLasso,LassoGeometry}.swift Viewport/{PageSwipe,PaperViewport}.swift \
  Navigation/*.swift Library/{NotebookOrganization,FilingVisit}.swift tests/lasso/{Marks,LinuxHost}.swift Navigation/Tests/Linux/Host.swift "$d/FolioInk.swift" -o "$d/connected"
