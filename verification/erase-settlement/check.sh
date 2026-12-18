#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $(uname -s) == Linux ]] || { echo 'Linux fixture only' >&2; exit 2; }
here=verification/erase-settlement
mode=${1:-}
case "$mode" in
  writer|writer99) cases=(before completed after delayed) ;;
  replacement) cases=(clean interrupted) ;;
  preview) cases=(before after delayed cancel cancelAfter contradiction early retire
                  owner canvas visit page revision archive completed lateFinal) ;;
  *) echo "usage: bash $here/check.sh writer|writer99|preview|replacement" >&2; exit 2 ;;
esac
fixture=97221dc17d1eb1991514cd3d296ba28126d26bad
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
ulimit -c 0
git show "$fixture:InkEditing/Tests/Reopen/Host.swift" > "$scratch/Host.swift" || {
  echo "Fetch public #99 first: git fetch --no-tags origin $fixture" >&2
  exit 2
}
[[ $(git hash-object "$scratch/Host.swift") == c7d086e78f247f2956f786de5e3d15fe81488611 ]]
for file in Storage/Sources/FolioStorage/PageStore.swift modules/apple/{FolioInk,InkPages,InkNotebook}.swift; do
  if [[ "$mode" == writer99 ]]; then
    git show "$fixture:$file" > "$scratch/$(basename "$file")"
  else
    cp "$file" "$scratch/"
  fi
done
sed -i 's/^import Darwin$/import Glibc/' "$scratch/PageStore.swift"
sed -e '1s/^#if os(iOS)$/#if os(Linux)/' -e '/^import PencilKit$/d' -e '/^import UIKit$/d' \
  -i "$scratch/FolioInk.swift"
swiftc -swift-version 5 -warnings-as-errors -module-cache-path "$scratch/modules" \
  "$scratch"/{PageStore,FolioInk,Host,InkPages,InkNotebook}.swift \
  "$here"/{ProvisionalErase,Check}.swift -o "$scratch/check"

failed=0
for order in "${cases[@]}"; do
  root="$scratch/$order"
  if timeout 20 "$scratch/check" "$root" "$mode" "$order"; then
    records=("$root.erase" "$root.undo" "$root")
  else
    rc=$?
    [[ $rc == 1 ]] || exit "$rc"
    failed=1
    # The history assertion exits immediately after Undo, before any Redo.
    records=("$root.erase" "$root")
  fi
  if [[ "$mode" == replacement ]]; then
    # One checkpoint, before any history command could overwrite the evidence.
    timeout 20 "$scratch/check" "$root" reopen replacement
    continue
  fi
  for saved in "${records[@]}"; do
    timeout 20 "$scratch/check" "$saved" reopen
  done
  echo "  $order cold reopen matched ${#records[@]} records with fresh history"
done
exit "$failed"
