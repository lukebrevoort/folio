#!/usr/bin/env bash
set -euo pipefail

cd -- "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout.}"
log=$(mktemp)
trap 'rm -f -- "$log"' EXIT

for attempt in 1 2; do
  status=0
  cargo +1.100.1 run --locked \
    --manifest-path vendor/ibex/crates/hermes-lean-sys-installer/Cargo.toml \
    -- --target aarch64-apple-ios-sim 2>&1 | tee "$log" || status=$?
  if [[ $status == 0 ]]; then exit 0; fi
  if [[ $attempt == 2 ]] || ! grep -Eq \
    'cannot download pinned Hermes bundle .*http status: (429|500|502|503|504)([^0-9]|$)' "$log"; then
    exit "$status"
  fi
  printf '%s\n' 'Transient Hermes download response. Retrying once in 5 seconds.'
  sleep 5
done
