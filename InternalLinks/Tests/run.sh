#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
swiftc -swift-version 5 -warnings-as-errors -module-cache-path "$scratch/cache" \
    InternalLinks/BoardLink.swift FolioLibrary/Sources/FolioLibrary/LibraryStore.swift \
    InternalLinks/Tests/Check.swift -o "$scratch/check"
"$scratch/check" seed "$scratch/data"
cp -R "$scratch/data" "$scratch/before"
"$scratch/check" reopen "$scratch/data"
diff -r "$scratch/before" "$scratch/data"
echo 'Synthetic catalog, membership, link and both ink sentinels unchanged'
