#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
export EXACT_ROOT=$(cd -- "$EXACT_ROOT" && pwd -P)
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export EXACT_APP_DIR="$scratch/library"
mkdir "$EXACT_APP_DIR"
cp "$root/library.contract" "$root/tests/library/"{app.contract,app.json,app.test.contract} "$EXACT_APP_DIR/"
cd "$EXACT_ROOT"
compiler=(cargo +1.100.1 run --quiet --locked -p contract --bin contract --)
"${compiler[@]}" build "$EXACT_APP_DIR/app.contract" --json --errors-only -o "$scratch/library.plan"
test -s "$scratch/library.plan"
"${compiler[@]}" test "$EXACT_APP_DIR/app.test.contract" > "$scratch/tests.json"
test -s "$scratch/tests.json"
case "${1:-ios}" in
  parse) exit 0 ;;
  ios|linux) ;;
  *) echo "Usage: bash tests/library/run.sh [ios|linux|parse]" >&2; exit 2 ;;
esac
cd "$EXACT_APP_DIR"
bun -e '
  const { run } = await import(`${process.env.EXACT_ROOT}/scripts/app-cli.mjs`);
  process.exit(await run({ dir: process.cwd(), name: "library", exact2: process.env.EXACT_ROOT, args: ["test", process.argv[1]] }));
' "${1:-ios}"
