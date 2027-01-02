#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
touch "$d/.synthetic-test"
swiftc -j 1 -swift-version 5 -warnings-as-errors Board/BoardModel.swift Board/BoardStore.swift Board/Tests/ObjectsCheck.swift -o "$d/check"
"$d/check" "$d"
"$d/check" "$d" cold
