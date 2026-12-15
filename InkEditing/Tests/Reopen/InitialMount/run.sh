#!/usr/bin/env bash
set -euo pipefail
umask 077
ulimit -c 0
cd "$(dirname "$0")/../../../.."
[[ $(uname -s) == Linux && $EUID -ne 0 ]] || { echo "Run on Linux as a non-root user." >&2; exit 1; }
: "${EXACT_ROOT:?Use the pinned Exact checkout}"
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
re=InkEditing/Tests/Reopen
t="$re/InitialMount"
python3 -I -B scripts/ios_inputs.py --stage "$d/stage"
python3 -I -B "$t/extract.py" "$d"
src="$d/stage/modules/apple"
sed -i 's/^import Darwin$/import Glibc/' "$src/PageStore.swift"
sed -i -e '1s/^#if os(iOS)$/#if os(Linux)/' -e '/^import PencilKit$/d' -e '/^import UIKit$/d' "$src/FolioInk.swift"
bash "$t/project.sh" "$d"
swiftc -j 2 "$@" -swift-version 5 -warnings-as-errors -module-cache-path "${SWIFT_MODULE_CACHE:-$d/cache}" \
  "$src"/*.swift "$re"/{Activation,Controls,CatalogTurns,FirstPage,Creation}.swift \
  "$d"/*.swift "$t"/*.swift -o "$d/test"
timeout 30 "$d/test" empty "$d/empty"
timeout 15 "$d/test" seed "$d/seed"
cp -R "$d/seed" "$d/first"
timeout 30 "$d/test" current "$d/first"
cp "$d/first/prior-projection" "$d/seed/"
result=0
for phase in refused destroy closed recovery race wrongEarlyBook wrongEarlyPage early prior priorEarly late retry; do
  # Separate processes and fresh copies; only retry -> cold shares a store.
  cp -R "$d/seed" "$d/$phase"
  if ! timeout 30 "$d/test" "$phase" "$d/$phase"; then
    result=1
  elif [[ $phase == retry ]]; then
    timeout 30 "$d/test" cold "$d/retry"
  fi
done
exit "$result"
