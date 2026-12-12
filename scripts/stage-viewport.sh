#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
stage=${1:?Expected staged Folio source directory}
mkdir -p "$stage/Viewport/Writer" "$stage/modules/apple"
cp "$root/Viewport/Writer/controls.contract" "$stage/Viewport/Writer/"
cp "$root/Viewport/"{CanvasNavigation,PageSwipe,PaperViewport}.swift \
   "$root/Viewport/Writer/WriterViewport.swift" "$root/modules/apple/InkNavigation.swift" \
   "$stage/modules/apple/"
