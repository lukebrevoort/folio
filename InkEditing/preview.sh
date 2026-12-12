#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
cat modules/apple/InkPages.swift InkEditing/InkPagesHook.swift.inc > "$d/InkPages.swift"
bash InkEditing/check.sh -D FOLIO_EDIT_REPLAY "$d/InkPages.swift" modules/apple/InkNotebook.swift \
    InkEditing/EditingSession.swift InkEditing/Tests/SessionCheck.swift "$@"
