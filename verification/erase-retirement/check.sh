#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $(uname -s) == Linux ]] || { echo 'Linux fixture only' >&2; exit 2; }
case "${1:-}" in -Onone|-O) ;; *) echo "usage: bash $0 -Onone|-O" >&2; exit 2 ;; esac
ulimit -c 0
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
host=97221dc17d1eb1991514cd3d296ba28126d26bad
git show "$host:InkEditing/Tests/Reopen/Host.swift" > "$scratch/Host.swift" || {
    echo "Fetch the inert host first with git fetch --no-tags origin $host" >&2
    exit 2
}
[[ $(git hash-object "$scratch/Host.swift") == c7d086e78f247f2956f786de5e3d15fe81488611 ]]
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$scratch/PageStore.swift"
sed -e '1s/^#if os(iOS)$/#if os(Linux)/' -e '/^import PencilKit$/d' -e '/^import UIKit$/d' \
    modules/apple/FolioInk.swift > "$scratch/FolioInk.swift"
swiftc -swift-version 5 -warnings-as-errors "$1" -module-cache-path "$scratch/modules" \
    "$scratch"/{PageStore,FolioInk,Host}.swift modules/apple/{InkNotebook,InkPages}.swift \
    verification/erase-retirement/Check.swift -o "$scratch/check"
failed=0
for order in clean completed restored pen penSwitch penPage interrupted detach delayed props lateBegin disabledBegin departed returned locked; do
    if timeout 20 "$scratch/check" "$scratch/$order" "$order"; then
        timeout 20 "$scratch/check" "$scratch/$order" reopen
    else
        failed=1
    fi
done
exit "$failed"
