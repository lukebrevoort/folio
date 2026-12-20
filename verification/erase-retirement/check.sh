#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
case "${1:-}" in -Onone|-O) ;; *) echo "usage: bash $0 -Onone|-O" >&2; exit 2 ;; esac
ulimit -c 0
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
host=97221dc17d1eb1991514cd3d296ba28126d26bad
if [[ -n ${ERASE_HOST:-} ]]; then
    cp "$ERASE_HOST" "$scratch/Host.swift"
else
    git show "$host:InkEditing/Tests/Reopen/Host.swift" > "$scratch/Host.swift" || {
        echo "Fetch the inert host first with git fetch --no-tags origin $host" >&2
        exit 2
    }
fi
[[ $(git hash-object "$scratch/Host.swift") == c7d086e78f247f2956f786de5e3d15fe81488611 ]]
store=Storage/Sources/FolioStorage/PageStore.swift
limit=(env)
case $(uname -s) in
    Linux)
        sed 's/^import Darwin$/import Glibc/' "$store" > "$scratch/PageStore.swift"
        limit=(timeout 20)
        ;;
    Darwin)
        cp "$store" "$scratch/PageStore.swift"
        echo 'import CoreGraphics' > "$scratch/FolioInk.swift"
        ;;
    *) exit 2 ;;
esac
sed -e '1s/^#if os(iOS)$/#if os(Linux) || os(macOS)/' -e '/^import PencilKit$/d' -e '/^import UIKit$/d' \
    modules/apple/FolioInk.swift >> "$scratch/FolioInk.swift"
swiftc -swift-version 5 -warnings-as-errors "$1" -module-cache-path "$scratch/modules" \
    "$scratch"/{PageStore,FolioInk,Host}.swift modules/apple/{InkNotebook,InkPages}.swift \
    verification/erase-retirement/Check.swift -o "$scratch/check"
failed=0
orders=(clean completed restored pen penSwitch penPage interrupted detach delayed props lateBegin
        disabledBegin departed returned locked after silent drained restoreRetry corrected freshPen
        handoff liftDetach liftReplace nextErase)
for order in "${orders[@]}"; do
    if "${limit[@]}" "$scratch/check" "$scratch/$order" "$order"; then
        "${limit[@]}" "$scratch/check" "$scratch/$order" reopen
    else
        failed=1
    fi
done
exit "$failed"
