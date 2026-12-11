#!/usr/bin/env bash
set -euo pipefail

revision=26396c4acb2ac22328b0f72f84af28f460e73c75
toolchain=1.100.1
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
cargo "+$toolchain" --version

compiler=(cargo "+$toolchain" run --quiet --locked -p contract --bin contract --)
sample=apps/hello/app.contract
positive=$("${compiler[@]}" build "$sample" --json --errors-only -o "$scratch/hello.plan")
printf 'Hello diagnostics: %s\n' "$positive"
test "$positive" = '[]'
test -s "$scratch/hello.plan"
sha256sum "$scratch/hello.plan"

exit_status=0
negative=$(printf 'component\n' | "${compiler[@]}" build "$sample" --stdin --json --errors-only) || exit_status=$?
printf 'Malformed Contract exit status: %s\n%s\n' "$exit_status" "$negative"
test "$exit_status" -eq 1
[[ "$negative" == *'"id":"syntax-expected-name"'* ]]
