#!/usr/bin/env bash
set -euo pipefail

revision=26396c4acb2ac22328b0f72f84af28f460e73c75
toolchain=1.100.1
app=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
if [[ $(bun --version) != 1.4.2 ]]; then
  printf "%s\n" "Folio requires Bun 1.4.2." >&2
  exit 1
fi
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT

exact_root=${EXACT_ROOT:-"$scratch/exact"}
if [[ -z ${EXACT_ROOT:-} ]]; then
  bash "$app/scripts/fetch-exact.sh" "$exact_root"
fi

exact_root=$(cd -- "$exact_root" && pwd -P)
cd -- "$exact_root"
actual=$(git rev-parse HEAD)
if [[ $actual != "$revision" ]]; then
  printf 'Exact source identity mismatch: expected %s, found %s\n' "$revision" "$actual" >&2
  exit 1
fi
if [[ -n $(git status --porcelain) ]]; then
  printf '%s\n' 'Use a clean Exact checkout for reproducible verification.' >&2
  exit 1
fi
export EXACT_ROOT="$exact_root"
bun install --frozen-lockfile
cargo "+$toolchain" --version

compiler=(cargo "+$toolchain" run --quiet --locked -p contract --bin contract --)
source="$app/app.contract"
exit_status=0
positive=$("${compiler[@]}" build "$source" --json --errors-only -o "$scratch/folio.plan") || exit_status=$?
printf 'Folio diagnostics: %s\n' "$positive"
if [[ $exit_status != 0 ]]; then exit "$exit_status"; fi
test "$positive" = '[]'
test -s "$scratch/folio.plan"
sha256sum "$scratch/folio.plan"

exit_status=0
negative=$(printf 'component\n' | "${compiler[@]}" build "$source" --stdin --json --errors-only) || exit_status=$?
printf 'Malformed Contract exit status: %s\n%s\n' "$exit_status" "$negative"
test "$exit_status" -eq 1
[[ "$negative" == *'"id":"syntax-expected-name"'* ]]
[[ "$negative" != *'"id":"analyze-ambient-api"'* ]]

for test_file in "$app"/tests/native/*.test.contract; do
  "${compiler[@]}" test "$test_file" > "$scratch/native-test.json"
  test -s "$scratch/native-test.json"
  printf 'Parsed native test: %s\n' "$(basename -- "$test_file")"
done

cd -- "$app"
bun test tests/bridge.test.mjs
