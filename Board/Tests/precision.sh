#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
swiftc -j 1 -swift-version 5 -warnings-as-errors Board/BoardModel.swift Board/BoardStore.swift Board/Tests/PrecisionCheck.swift -o "$d/check"
"$d/check" "$d"
