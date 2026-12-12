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

# Platform touch exercises PKCanvasView on this separate synthetic store.
cp "$root/tests/native/ink.test.contract" "$stage/"
log=$(mktemp)
trap 'rm -f -- "$log"' EXIT
result=0
for attempt in 1 2; do
  result=0
  bun "$exact/scripts/agent.mjs" ios --app "$stage" --touch platform \
    --storage folio-native-ink-check --reset-storage --test "$stage/ink.test.contract" \
    2>&1 | tee "$log" || result=$?
  if [[ $result == 0 ]]; then exit 0; fi
  # Retry only the pinned runner's pre-test startup error; assertion failures
  # are kept as-is. This reuses the built app on the same disposable Simulator.
  if [[ $attempt == 2 ]] || ! grep -Fq 'the touch runner did not start (no hello in 30 s)' "$log"; then
    exit "$result"
  fi
  printf '%s\n' 'Retrying the Exact touch runner startup once.' >&2
done
