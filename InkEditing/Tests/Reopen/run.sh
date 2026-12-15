#!/usr/bin/env bash
# Linux only. Keep FolioInk's actual module, callbacks, and queue. Substitute
# the unavailable host types, never a second writer or a simulated disk.
set -euo pipefail
cd "$(dirname "$0")/../../.."
[[ $(uname -s) == Linux && $EUID -ne 0 ]] || { echo "Run on Linux as a non-root user." >&2; exit 1; }
d=$(mktemp -d)
trap 'chmod u+w "$d/book/folio-pages" 2>/dev/null || true; rm -rf -- "$d"' EXIT
python3 -I -B scripts/ios_inputs.py --stage "$d/stage"
src="$d/stage/modules/apple"
sed -i 's/^import Darwin$/import Glibc/' "$src/PageStore.swift"
sed -i -e '1s/^#if os(iOS)$/#if os(Linux)/' -e '/^import PencilKit$/d' -e '/^import UIKit$/d' \
  "$src/FolioInk.swift"
swiftc "$@" -swift-version 5 -warnings-as-errors -module-cache-path "${SWIFT_MODULE_CACHE:-$d/cache}" \
  "$src"/*.swift InkEditing/Tests/Reopen/{Host,Check,Activation,Controls,CatalogTurns,FirstPage,Creation}.swift -o "$d/check"
for phase in empty interrupt recover verify; do
  "$d/check" "create-$phase" "$d/empty"
done
if [[ ${FOLIO_CLEAN_START_ONLY:-0} == 1 ]]; then exit 0; fi
for interruption in reserved published decode; do
  "$d/check" first-seed-empty "$d/interrupted-$interruption"
  "$d/check" first-interrupt-"$interruption" "$d/interrupted-$interruption"
  "$d/check" first-recover "$d/interrupted-$interruption"
done
for kind in empty reserved published missing conflict pending orphan stale multiple ambiguous wrong-receipt; do
  "$d/check" first-seed-"$kind" "$d/first-$kind"
  "$d/check" first-open-"$kind" "$d/first-$kind"
  case "$kind" in
    empty|reserved|published)
      "$d/check" first-cold "$d/first-$kind"
      "$d/check" first-verify "$d/first-$kind" ;;
  esac
done
if [[ ${FOLIO_FIRST_PAGE_ONLY:-0} == 1 ]]; then exit 0; fi
"$d/check" turn-legacy-fence "$d/legacy-fence"
for action in newPage openPage library; do
  for notification in untouched immediate delayed; do
    case_id="departure-$action-$notification"
    "$d/check" catalog-seed "$d/$case_id" >/dev/null
    "$d/check" "turn-$case_id" "$d/$case_id"
  done
done
for route in unqualified refusal captured late interrupted held-pan held-late held-refusal held; do
  "$d/check" catalog-seed "$d/turn-$route" >/dev/null
  "$d/check" "turn-$route" "$d/turn-$route"
  if [[ "$route" == refusal || "$route" == captured || "$route" == held-refusal || "$route" == held ]]; then
    "$d/check" turn-cold "$d/turn-$route"
    "$d/check" turn-verify "$d/turn-$route"
  fi
done
"$d/check" catalog-seed "$d/attachment" >/dev/null
"$d/check" catalog-attachment "$d/attachment"
"$d/check" catalog-seed-many "$d/many" >/dev/null
"$d/check" catalog-many "$d/many"
for phase in unqualified controls; do
  "$d/check" "$phase" "$d/$phase"
done
# Each launch must acquire the single writer lock and reconstruct state from disk.
for phase in write edit verify; do
  "$d/check" "$phase" "$d/book"
done

for phase in seed switch cold verify alias legacy mixed mixed-cold duplicate; do
  "$d/check" "catalog-$phase" "$d/catalog"
done

for risk in empty existing unlisted order active pendingCreation reservation; do
  root="$d/conflict-$risk"
  "$d/check" catalog-seed "$root" >/dev/null
  if [[ "$risk" != empty ]]; then "$d/check" catalog-legacy "$root"; fi
  "$d/check" "catalog-collision-$risk" "$root"
done
