#!/usr/bin/env bash
# Type-check the component as an import of the real entry. Do not launch a
# second app or represent the import-only plan as an integrated preview.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
compiler=${CONTRACT_BIN:-"$EXACT_ROOT/target/debug/contract"}
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
cp app.json ./*.contract "$d/"
if ! grep -q 'from "./saved-library.contract"' app.contract; then
  { echo 'use SavedLibrary, SavedShelf from "./saved-library.contract"'; cat app.contract; } > "$d/app.contract"
fi
"$compiler" build "$d/app.contract" --stdin --json --errors-only -o "$d/checked.plan" < "$d/app.contract"
test -s "$d/checked.plan"
echo "PASS primary entry imports SavedLibrary"
sed 's/openNotebook(shelf.visit/openNotebook(shelf.wrongVisit/' saved-library.contract > "$d/saved-library.contract"
if "$compiler" build "$d/app.contract" --stdin --json --errors-only -o "$d/bad.plan" < "$d/app.contract" > "$d/error.json"; then
  echo 'FAIL compiler ignored wrong Library field' >&2
  exit 1
fi
grep -q 'type-unknown-field' "$d/error.json"
grep -q 'wrongVisit' "$d/error.json"
echo "PASS wrong visit field rejected"
