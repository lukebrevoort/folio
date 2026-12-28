#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
test "$(uname -s)" = Linux
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$work/PageStore.swift"
for mode in -Onone -O; do
  swiftc -swift-version 5 -warnings-as-errors -j 1 "$mode" -module-cache-path "$work/cache" \
    "$work/PageStore.swift" modules/apple/{InkPages,InkNotebook}.swift \
    Viewport/{PageSwipe,PaperViewport}.swift Navigation/*.swift \
    Library/{NotebookOrganization,FilingVisit}.swift PDF/*.swift PDF/Rendering/*.swift \
    Thumbnails/CommittedThumbnail.swift Thumbnails/Scheduling/ThumbnailScheduler.swift \
    Thumbnails/Tests/SchedulingCheck.swift -o "$work/check"
  echo "Thumbnail scheduler $mode"
  "$work/check" "$work/$mode"
done
