#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
store=Storage/Sources/FolioStorage/PageStore.swift
extra=()
if [[ $(uname -s) == Linux ]]; then
  sed 's/^import Darwin$/import Glibc/' "$store" > "$d/PageStore.swift"
  store="$d/PageStore.swift"
else
  extra=(-Xfrontend -import-module -Xfrontend CoreGraphics)
fi
for mode in -Onone -O; do
  echo "PDF Library $mode"
  swiftc -j 1 -swift-version 5 -warnings-as-errors "$mode" -module-cache-path "$d/cache" "${extra[@]}" \
    "$store" modules/apple/{InkPages,InkNotebook}.swift Viewport/{PageSwipe,PaperViewport}.swift \
    Navigation/*.swift Library/{NotebookOrganization,FilingVisit}.swift PDF/*.swift PDF/Tests/TestReader.swift PDF/Rendering/*.swift \
    PDF/Library/*.swift Pages/PageSelection.swift Paper/{NotebookPaper,PaperPattern}.swift PDF/Library/Tests/*.swift -o "$d/check"
  python3 -B PDF/Library/Tests/check.py "$d/check" "$d/$mode"
done
