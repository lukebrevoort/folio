#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
export XDG_CACHE_HOME="$d/cache"
flags=(-swift-version 5 -warnings-as-errors -module-cache-path "$d/cache" -I "$d" -L "$d")
module() {
    local name=$1
    shift
    swiftc "${flags[@]}" -parse-as-library -emit-module -emit-module-path "$d/$name.swiftmodule" \
      -emit-library -static -module-name "$name" "$@" -o "$d/lib$name.a"
}
store=Storage/Sources/FolioStorage/PageStore.swift
if [[ $(uname -s) == Linux ]]; then
    sed 's/^import Darwin$/import Glibc/' "$store" > "$d/PageStore.swift"
    store="$d/PageStore.swift"
fi
module FolioStorage "$store"
module FolioLibrary FolioLibrary/Sources/FolioLibrary/*.swift
module NotebookPages NotebookPages/Sources/NotebookPages/*.swift
swiftc "${flags[@]}" PDF/{Transfer,QuartzCodec,Notebook}.swift PDF/Tests/{FixtureCodec,NotebookCheck}.swift \
    -lNotebookPages -lFolioLibrary -lFolioStorage -o "$d/notebook"
cd "$d"
python3 -B "$root/PDF/Tests/notebook.py" "$d/notebook"
