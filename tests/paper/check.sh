#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
fixture=$PWD
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
swiftc ../../Paper/Paper.swift main.swift -o "$scratch/check"
"$scratch/check"
swiftc -frontend -parse -target arm64-apple-ios17.0 ../../Paper/Paper.swift modules/apple/*.swift
(
  cd -- "$EXACT_ROOT"
  compiler=(cargo +1.100.1 run --quiet --locked -p contract --bin contract --)
  "${compiler[@]}" build "$fixture/app.contract" --json --errors-only -o "$scratch/paper.plan"
  test -s "$scratch/paper.plan"
  "${compiler[@]}" test "$fixture/app.test.contract" > "$scratch/test.json"
  test -s "$scratch/test.json"
  wc -c "$scratch/paper.plan" "$scratch/test.json"
)
