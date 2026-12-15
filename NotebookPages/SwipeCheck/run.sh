#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
store=Storage/Sources/FolioStorage/PageStore.swift
if [[ $(uname -s) == Linux ]]; then
  sed 's/^import Darwin$/import Glibc/' "$store" > "$out/PageStore.swift"
  store="$out/PageStore.swift"
fi
module() {
  local name=$1
  shift
  swiftc "${options[@]}" -module-name "$name" -emit-module -emit-module-path "$out/$name.swiftmodule" \
    -emit-object "$@" -o "$out/$name.o"
}
for mode in -Onone -O; do
  options=(-swift-version 5 -warnings-as-errors -parse-as-library -whole-module-optimization
           -module-cache-path "${SWIFT_MODULE_CACHE:-$out/cache}" -I "$out" "$mode")
  module FolioStorage "$store"
  module FolioLibrary FolioLibrary/Sources/FolioLibrary/*.swift
  module NotebookPages -D SWIFT_PACKAGE NotebookPages/Sources/NotebookPages/*.swift
  swiftc "${options[@]}" "$out"/*.o Viewport/{PaperViewport,PageSwipe}.swift \
    NotebookPages/SwipeCheck/Check.swift -o "$out/check"
  echo "Catalog swipe $mode"
  "$out/check" clean "$out/$mode-clean"
  "$out/check" seed "$out/$mode-normal"
  "$out/check" verify "$out/$mode-normal"
  "$out/check" interrupt "$out/$mode-interrupted"
  "$out/check" recover "$out/$mode-interrupted"
  "$out/check" verify "$out/$mode-interrupted"
done
