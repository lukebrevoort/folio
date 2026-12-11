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
  git init -q "$exact_root"
  git -C "$exact_root" fetch --depth=1 https://github.com/expo/exact.git "$revision"
  git -C "$exact_root" switch --detach FETCH_HEAD
fi

exact_root=$(cd -- "$exact_root" && pwd -P)
cd -- "$exact_root"
test "$(git rev-parse HEAD)" = "$revision"
test -z "$(git status --porcelain)"
export EXACT_ROOT="$exact_root"
bun install --frozen-lockfile
cargo "+$toolchain" --version

compiler=(cargo "+$toolchain" run --quiet --locked -p contract --bin contract --)
source="$app/app.contract"
positive=$("${compiler[@]}" build "$source" --json --errors-only -o "$scratch/folio.plan")
printf 'Folio diagnostics: %s\n' "$positive"
test "$positive" = '[]'
test -s "$scratch/folio.plan"
sha256sum "$scratch/folio.plan"

exit_status=0
negative=$(printf 'component\n' | "${compiler[@]}" build "$source" --stdin --json --errors-only) || exit_status=$?
printf 'Malformed Contract exit status: %s\n%s\n' "$exit_status" "$negative"
test "$exit_status" -eq 1
[[ "$negative" == *'"id":"syntax-expected-name"'* ]]
[[ "$negative" != *'"id":"analyze-ambient-api"'* ]]

cd -- "$app"
bun test tests/bridge.test.mjs
