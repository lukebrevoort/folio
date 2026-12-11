#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
exact=$(cd -- "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout.}" && pwd -P)
test "$(git -C "$exact" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test "$(uname -s)" = Darwin || { printf '%s\n' 'The Folio simulator requires macOS.' >&2; exit 1; }
test "$(bun --version)" = 1.4.2 || { printf '%s\n' 'Folio requires Bun 1.4.2.' >&2; exit 1; }

if ! compgen -G "$root/modules/apple/*.swift" >/dev/null; then
  printf '%s\n' 'The native ink module is missing from this candidate.' >&2
  exit 1
fi

# This is the iOS build verb selected by the pinned Exact app CLI.
cd -- "$root"
exec bun "$exact/host/apple/build.mjs" --ios --run "$root"
