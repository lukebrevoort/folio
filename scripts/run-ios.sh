#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
exact=$(cd -- "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout.}" && pwd -P)
test "$(git -C "$exact" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test "$(uname -s)" = Darwin || { printf '%s\n' 'The Folio simulator requires macOS.' >&2; exit 1; }
test "$(bun --version)" = 1.4.2 || { printf '%s\n' 'Folio requires Bun 1.4.2.' >&2; exit 1; }
case "${1:-}" in
  ''|--smoke|--build-only) ;;
  *) printf '%s\n' 'Usage: bash scripts/run-ios.sh [--smoke|--build-only]' >&2; exit 2 ;;
esac

# Exact snapshots Swift sources in modules/apple. Stage only authored inputs,
# reusing the merged PageStore implementation without another maintained copy.
stage="$root/.exact/folio-ios"
mkdir -p "$stage/modules/apple"
cp "$root/"{app.contract,toolbar.contract,app.json,app.ts} "$stage/"
cp "$root/modules/apple/"{FolioInk.swift,InkNotebook.swift,InkPages.swift} "$stage/modules/apple/"
cp "$root/Storage/Sources/FolioStorage/PageStore.swift" "$stage/modules/apple/"

cd -- "$stage"
export EXACT_ROOT="$exact" EXACT_APP_DIR="$stage" EXACT_FEEDBACK=0
if [[ ${1:-} == --build-only ]]; then
  exec bun "$exact/host/apple/build.mjs" --ios --no-install --json "$stage"
fi
bun "$exact/host/apple/build.mjs" --ios --run "$stage"
if [[ ${1:-} != --smoke ]]; then exit 0; fi

# On a fresh simulator, the first launch creates exactly one blank page.
set -- 'clock data' 'expect tree has "folio-ink"' 'expect tree has "pen-toolbar"' \
  'expect text "pages" == "Page 1"' 'rotate portrait'
if [[ -n ${FOLIO_CAPTURE_DIR:-} ]]; then
  mkdir -p "$FOLIO_CAPTURE_DIR"
  capture=$(cd -- "$FOLIO_CAPTURE_DIR" && pwd -P)
  set -- "$@" "screenshot '$capture/portrait.png' window"
fi
set -- "$@" 'tap "new-page"' 'clock data' 'expect text "pages" == "Page 2"' \
  'tap "pages"' 'tap "Page 1"' 'clock data' 'expect text "pages" == "Page 1"' \
  'rotate landscapeLeft' 'expect tree has "pen-toolbar"'
if [[ -n ${FOLIO_CAPTURE_DIR:-} ]]; then
  set -- "$@" "screenshot '$capture/landscape.png' window"
fi
bun "$exact/scripts/agent.mjs" ios --app "$stage" "$@"
