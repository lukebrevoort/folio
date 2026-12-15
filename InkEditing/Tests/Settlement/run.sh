#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
[[ $(uname -s) == Linux && $EUID -ne 0 ]] || exit 1
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
ulimit -c 0
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift >"$d/PageStore.swift"
sed -e '1s/^#if os(iOS)$/#if os(Linux)/' -e '/^import PencilKit$/d' -e '/^import UIKit$/d' \
  modules/apple/FolioInk.swift >"$d/FolioInk.swift"
swiftc "$@" -swift-version 5 -warnings-as-errors -module-cache-path "$d/cache" \
  "$d"/{PageStore,FolioInk}.swift modules/apple/{InkNotebook,InkPages}.swift \
  InkEditing/Tests/Reopen/Host.swift InkEditing/Tests/Settlement/Check.swift -o "$d/check"
for order in before silentBefore completed silentAfter after burst lateFinal silentFinal afterSettlement refresh consecutive takeover; do
  "$d/check" "$d/$order" "$order" write
  "$d/check" "$d/$order" "$order" reopen
done
