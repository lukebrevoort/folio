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
  swiftc "${options[@]}" "$out"/*.o NotebookPages/CreationCheck/Check.swift -o "$out/check"
  echo "Catalog creation $mode"
  for phase in fresh ink direct reopen; do
    "$out/check" "$phase" "$out/$mode-direct"
  done
  for phase in fresh ink place reserve interrupted publish reopen; do
    "$out/check" "$phase" "$out/$mode-interrupted"
  done
done
