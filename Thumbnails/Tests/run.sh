#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$d/PageStore.swift"
swiftc -frontend -parse -target arm64-apple-ios17.0-simulator Thumbnails/*.swift
swiftc -swift-version 5 -warnings-as-errors -module-cache-path "$d/cache" "$d/PageStore.swift" \
 modules/apple/{InkPages,InkNotebook}.swift Viewport/{PageSwipe,PaperViewport}.swift Navigation/*.swift \
 Library/{NotebookOrganization,FilingVisit}.swift PDF/*.swift PDF/Rendering/*.swift Thumbnails/*.swift Thumbnails/Tests/Check.swift -o "$d/check"
"$d/check" "$d"
