#!/usr/bin/env bash
# Synthetic Linux QA. Use a private scratch directory and both Swift modes.
set -euo pipefail
shopt -s nullglob
cd "$(dirname "$0")/../../.."
test "$(uname -s)" = Linux
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$d/PageStore.swift"
# Syntax only. The Apple SDK and Files presenter are outside this Linux gate.
swiftc -frontend -parse -target arm64-apple-ios17.0 PDF/Export/*.swift
for mode in -Onone -O; do
    echo "Saved PDF copy $mode"
    swiftc -j 1 -swift-version 5 -warnings-as-errors "$mode" -module-cache-path "$d/cache" \
        "$d/PageStore.swift" modules/apple/{InkPages,InkNotebook}.swift Viewport/{PageSwipe,PaperViewport}.swift \
        Navigation/*.swift Library/{NotebookOrganization,FilingVisit}.swift PDF/*.swift PDF/Library/*.swift Pages/PageSelection.swift Paper/{NotebookPaper,PaperPattern}.swift PDF/Tests/TestReader.swift \
        PDF/Export/*.swift PDF/Export/Tests/*.swift -o "$d/check"
    python3 -B PDF/Export/Tests/check.py "$d/check" "$d/$mode"
done
