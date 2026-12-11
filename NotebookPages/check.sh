#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $(uname -s) == Linux ]]; then
  scratch=$(mktemp -d)
  trap 'rm -rf -- "$scratch"' EXIT
  for package in FolioLibrary Storage NotebookPages; do
    mkdir "$scratch/$package"
    cp -R "$package"/{Package.swift,Sources,Tests} "$scratch/$package/"
  done
  cd "$scratch"
  store=Storage/Sources/FolioStorage/PageStore.swift
  sed -i 's/^import Darwin$/import Glibc/' "$store"
fi
swift test --package-path NotebookPages -Xswiftc -warnings-as-errors "$@"
