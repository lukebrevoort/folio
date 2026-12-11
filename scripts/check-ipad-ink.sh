#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
exact=$(cd -- "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout.}" && pwd -P)
stage="$root/.exact/folio-ios"
test "$(uname -s)" = Darwin
test "$(git -C "$exact" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test -f "$stage/modules/apple/FolioInk.swift" ||
  { printf '%s\n' 'Run bash scripts/run-ios.sh --smoke first.' >&2; exit 1; }

cd -- "$stage"
export EXACT_ROOT="$exact" EXACT_APP_DIR="$stage" EXACT_FEEDBACK=0

# A dedicated synthetic store keeps this run separate from the mount smoke.
# Platform touch on the Simulator exercises PKCanvasView with simulated input.
bun "$exact/scripts/agent.mjs" ios --app "$stage" --touch platform \
  --storage folio-native-ink-check --reset-storage \
  'rotate portrait' 'clock data' 'expect text "pages" == "Page 1"' \
  'expect disabled "undo"' \
  'tap "folio-ink" drag 125 45 from 100 120 over 240' \
  'clock data' 'expect enabled "undo"' \
  'tap "undo"' 'clock data' 'expect disabled "undo"' 'expect enabled "redo"' \
  'tap "redo"' 'clock data' 'expect enabled "undo"' \
  'tap "new-page"' 'clock data' 'expect text "pages" == "Page 2"' 'expect disabled "undo"' \
  'tap "pages"' 'tap "Page 1"' 'clock data' 'expect text "pages" == "Page 1"' \
  'expect enabled "undo"' 'expect tree missing "unsaved-ink"'
