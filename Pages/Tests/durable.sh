#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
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
swiftc -j 1 -swift-version 5 -warnings-as-errors -module-cache-path "$d/cache" "${extra[@]}" \
  "$store" modules/apple/{InkPages,InkNotebook}.swift Viewport/{PageSwipe,PaperViewport}.swift \
  Navigation/*.swift Library/{NotebookOrganization,FilingVisit}.swift \
  Pages/{PageSelection,PageStoreBoundary}.swift Pages/Tests/DurabilityCheck.swift -o "$d/check"
for phase in seed reserve rollback copied trashed restored; do
  "$d/check" "$phase" "$d/book"
done
