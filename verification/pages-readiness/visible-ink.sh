#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
suite=verification/pages-readiness
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$stage/PageStore.swift"
swiftc -j 1 -swift-version 5 -warnings-as-errors -module-cache-path "$stage/modules" \
  "$stage/PageStore.swift" modules/apple/{InkPages,InkNotebook}.swift "$suite/VisibleInk.swift" \
  -o "$stage/probe"
python3 -IB "$suite/visible_ink.py" "$stage"
