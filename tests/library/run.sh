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
case "${2:-app}" in
  app|resume|first) fixture="${2:-app}" ;;
  *) echo "Choose app, resume or first for the Library fixture." >&2; exit 2 ;;
esac
cp "$root/library.contract" "$root/tests/library/app.json" "$EXACT_APP_DIR/"
cp "$root/tests/library/$fixture.contract" "$EXACT_APP_DIR/app.contract"
cp "$root/tests/library/$fixture.test.contract" "$EXACT_APP_DIR/app.test.contract"
cd "$EXACT_ROOT"
compiler=(cargo +1.100.1 run --quiet --locked -p contract --bin contract --)
"${compiler[@]}" build "$EXACT_APP_DIR/app.contract" --json --errors-only -o "$scratch/library.plan"
test -s "$scratch/library.plan"
"${compiler[@]}" test "$EXACT_APP_DIR/app.test.contract" > "$scratch/tests.json"
test -s "$scratch/tests.json"
case "${1:-ios}" in
  parse) exit 0 ;;
  ios|linux) ;;
  *) echo "Usage: bash tests/library/run.sh [ios|linux|parse] [app|resume|first]" >&2; exit 2 ;;
esac
cd "$EXACT_APP_DIR"
run_library_exact() {
  bun -e '
    const { run } = await import(`${process.env.EXACT_ROOT}/scripts/app-cli.mjs`);
    process.exit(await run({ dir: process.cwd(), name: "library", exact2: process.env.EXACT_ROOT, args: process.argv.slice(1) }));
  ' "$@"
}
# The Linux test driver opens an existing host. Build this scratch app first.
if [[ "${1:-ios}" == linux ]]; then
  run_library_exact linux
fi
run_library_exact test "${1:-ios}"
