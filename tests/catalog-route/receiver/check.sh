#!/usr/bin/env bash
# Disposable Linux builds only. The receiver never links PencilKit or the legacy notebook.
set -euo pipefail
umask 077
test "$(uname -s)" = Linux
here=$(cd "$(dirname "$0")" && pwd -P)
root=$(cd "$here/../../.." && pwd -P)
cd "$root"
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
mode=${1:-5}
case "$mode" in 5) flags=(-Onone) ;; 6) flags=(-O) ;; *) exit 2 ;; esac
export FOLIO_TEST_ROOT="$d"
compiler=(swiftc -parse-as-library -warnings-as-errors -swift-version "$mode" "${flags[@]}" -I "$d" -L "$d" -module-cache-path "$d/cache")
module() {
  local name=$1
  shift
  "${compiler[@]}" -emit-module -emit-library -static -module-name "$name" -o "$d/lib$name.a" "$@"
}
# Follow the package's Linux check.sh portability substitution.
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$d/PageStore.swift"
module FolioStorage "$d/PageStore.swift"
module FolioLibrary FolioLibrary/Sources/FolioLibrary/{LibraryStore,LibraryPlacement}.swift
sources=NotebookPages/Sources/NotebookPages
units=("$sources/NotebookPages.swift")
if [[ -f "$sources/CatalogReceiver.swift" ]]; then units+=("$sources/CatalogReceiver.swift"); fi
module NotebookPages "${units[@]}"
link=(-lNotebookPages -lFolioLibrary -lFolioStorage)
{ echo 'import FolioStorage'; cat modules/apple/InkPages.swift; } > "$d/InkPages.swift"
"${compiler[@]}" "$here/Seed.swift" "$d/InkPages.swift" modules/apple/InkNotebook.swift "${link[@]}" -o "$d/seed"
if [[ ${2:-} == staged ]]; then
  # Compile the seven direct outputs with the test host and a compile-only
  # check for the otherwise excluded iOS session declaration.
  # No -I or -L to the modules used by the separate fixture writer above.
  python3 -IB "$here/stage.py" "$d/direct" "$d/SessionCompileProbe.swift"
  sed -i 's/^import Darwin$/import Glibc/' "$d/direct/PageStore.swift"
  swiftc -swift-version "$mode" "${flags[@]}" -parse-as-library -warnings-as-errors \
    -module-name ExactAppModules -module-cache-path "$d/cache" -D STAGED_CATALOG \
    "$d/direct/"*.swift "$d/SessionCompileProbe.swift" "$here/Host.swift" -o "$d/receiver"
elif [[ -z ${2:-} ]]; then
  "${compiler[@]}" "$here/Host.swift" "${link[@]}" -o "$d/receiver"
else
  exit 2
fi
timeout 30s bun --no-install "$here/check.mjs" "${2:-}"
