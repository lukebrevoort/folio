#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
export EXACT_ROOT=$(cd "$EXACT_ROOT" && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

swiftc -warnings-as-errors -module-cache-path "$scratch/modules" \
  feedback/native/SelectionFeedback.swift tests/native-feedback/Check.swift -o "$scratch/mock"
export FOLIO_RECEIPTS="$scratch/receipts.tsv"
"$scratch/mock" "$FOLIO_RECEIPTS"

# Reuse the pinned runner and its actual production-member checks without editing them.
mkdir -p "$scratch/feedback" "$scratch/tests/selection-feedback"
bash scripts/stage-viewport.sh "$scratch"
cp app.json app.contract toolbar.contract "$scratch/"
cp feedback/selection.contract "$scratch/feedback/"
cp tests/selection-feedback/run.sh "$scratch/tests/selection-feedback/"
cat tests/selection-feedback/check.rs tests/native-feedback/receipts.rs > "$scratch/tests/selection-feedback/check.rs"
bash "$scratch/tests/selection-feedback/run.sh"
