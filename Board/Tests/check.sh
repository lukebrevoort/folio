#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
swiftc -j 1 -swift-version 5 -warnings-as-errors Board/BoardModel.swift Board/BoardStore.swift Board/Tests/Check.swift -o "$d/board"
"$d/board" "$d"
if [[ "$(uname -s)" == Darwin ]]; then
  swiftc -j 1 -swift-version 5 -warnings-as-errors Board/BoardModel.swift Board/BoardRender.swift Board/Tests/RenderCheck.swift -o "$d/render"
  "$d/render"
fi
