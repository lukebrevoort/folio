#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $(uname -s) == Linux ]] || { echo "This test uses Linux host doubles." >&2; exit 2; }
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
ulimit -c 0
export CLANG_MODULE_CACHE_PATH="$scratch/clang"
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$scratch/PageStore.swift"

# Extract only the iOS writer body, without platform imports or the non-iOS
# placeholder. Keep the app's platform guards and all production files intact.
source=modules/apple/FolioInk.swift
grep -qx '#if os(iOS)' <(head -1 "$source")
grep -qx 'let exactModule: ExactModule.Type = ExactModule.self' "$source"
{
    echo 'import Foundation'
    # Include the actual LassoPreview image calls against DragHost records.
    # Leave all other platform branches alone, including PencilKit capture.
    sed -n '/^final class FolioInkModule:/,/^#else$/ { /^#else$/!p; }' "$source" |
      sed '/^private final class LassoPreview {$/,/^}$/ s/#if canImport(UIKit)$/#if true/'
    cat Navigation/Tests/Linux/Drain.swift
} > "$scratch/Writer.swift"
modes=(-Onone -O)
if [[ ${1:-} == --entry ]]; then modes=(-Onone); fi
for mode in "${modes[@]}"; do
    "${SWIFTC:-swiftc}" -swift-version 5 -warnings-as-errors "$mode" -module-cache-path "$scratch/modules" \
      "$scratch/PageStore.swift" modules/apple/{InkPages,InkNotebook,InkLasso,LassoGeometry}.swift \
      Navigation/*.swift Library/{NotebookOrganization,FilingVisit}.swift Viewport/{PageSwipe,PaperViewport}.swift Navigation/Tests/Linux/Host.swift \
      tests/lasso/{Marks,LinuxHost,DragHost,Mount}.swift tests/eraser/Modes.swift "$scratch/Writer.swift" -o "$scratch/source"
    if [[ ${1:-} == --entry ]]; then
        bash tests/lasso/entry.sh "$scratch"
        exit
    fi
    echo "Folio writer on Linux host doubles $mode"
    "$scratch/source" write "$scratch/notebook$mode"
    "$scratch/source" reopen "$scratch/notebook$mode"
done
