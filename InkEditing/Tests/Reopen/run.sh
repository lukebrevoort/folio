#!/usr/bin/env bash
# Linux only. Keep FolioInk's actual module, callbacks, and queue. Substitute
# the unavailable host types, never a second writer or a simulated disk.
set -euo pipefail
cd "$(dirname "$0")/../../.."
[[ $(uname -s) == Linux && $EUID -ne 0 ]] || { echo "Run on Linux as a non-root user." >&2; exit 1; }
d=$(mktemp -d)
trap 'chmod u+w "$d/book/folio-pages" 2>/dev/null || true; rm -rf -- "$d"' EXIT
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift >"$d/PageStore.swift"
sed -e '1s/^#if os(iOS)$/#if os(Linux)/' -e '/^import PencilKit$/d' -e '/^import UIKit$/d' \
  modules/apple/FolioInk.swift >"$d/FolioInk.swift"
swiftc "$@" -swift-version 5 -warnings-as-errors -module-cache-path "$d/cache" \
  "$d"/{PageStore,FolioInk}.swift modules/apple/{InkNotebook,InkPages}.swift \
  InkEditing/Tests/Reopen/{Host,Check}.swift -o "$d/check"
# Each launch must acquire the single writer lock and reconstruct state from disk.
for phase in write edit verify; do
  "$d/check" "$phase" "$d/book"
done
