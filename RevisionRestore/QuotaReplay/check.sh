#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
cat modules/apple/InkPages.swift InkEditing/InkPagesHook.swift.inc > "$d/InkPages.swift"
store=Storage/Sources/FolioStorage/PageStore.swift
if [[ $(uname -s) == Linux ]]; then
  sed 's/^import Darwin$/import Glibc/' "$store" > "$d/PageStore.swift"
  store="$d/PageStore.swift"
fi
swiftc "$@" -swift-version 5 -warnings-as-errors -D FOLIO_EDIT_REPLAY -module-cache-path "$d/cache" \
  "$store" "$d/InkPages.swift" modules/apple/InkNotebook.swift \
  InkEditing/{EditingSession,InkEditor,PrecisionEraser}.swift \
  RevisionRestore/QuotaReplay/{History,Check}.swift -o "$d/check"
"$d/check"
