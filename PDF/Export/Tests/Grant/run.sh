#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../../.."
test "$(uname -s)" = Linux
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$d/PageStore.swift"
swiftc -j 1 -swift-version 5 -warnings-as-errors -module-cache-path "$d/cache" \
    "$d/PageStore.swift" modules/apple/{InkPages,InkNotebook}.swift Viewport/{PageSwipe,PaperViewport}.swift \
    Navigation/*.swift Library/{NotebookOrganization,FilingVisit}.swift PDF/*.swift PDF/Library/*.swift Pages/PageSelection.swift Paper/{NotebookPaper,PaperPattern}.swift \
    PDF/Tests/TestReader.swift PDF/Export/*.swift PDF/Export/Tests/Grant/*.swift -o "$d/check"
python3 -B - "$d" <<'PY'
import sys
from pathlib import Path
import pymupdf
root = Path(sys.argv[1])
with pymupdf.open() as doc:
    for i in range(3):
        doc.new_page(width=300+i, height=400).insert_text((20, 50), f"Sheet {i+1}")
    doc.save(root / "Three.pdf")
    doc.select([0, 2])
    doc.save(root / "Pair.pdf")
PY
"$d/check" "$d"
