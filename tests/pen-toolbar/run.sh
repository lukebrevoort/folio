#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
exact_root=$(cd -- "$EXACT_ROOT" && pwd -P)
revision=26396c4acb2ac22328b0f72f84af28f460e73c75
test "$(git -C "$exact_root" rev-parse HEAD)" = "$revision"

scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
fixture="$scratch/pen-toolbar"
mkdir "$fixture"
cp "$root/toolbar.contract" "$fixture/"
cp "$root/writing-chrome.contract" "$fixture/"
cp "$root/tests/pen-toolbar/"{app.contract,app.json,app.test.contract} "$fixture/"

export EXACT_ROOT="$exact_root" EXACT_APP_DIR="$fixture"
(
  cd -- "$exact_root"
  cargo +1.100.1 run --quiet --locked -p contract --bin contract -- \
    build "$fixture/app.contract" --json --errors-only -o "$fixture/app.plan"
)
test -s "$fixture/app.plan"

cd -- "$fixture"
bun -e '
  const { run } = await import(`${process.env.EXACT_ROOT}/scripts/app-cli.mjs`);
  process.exit(await run({ dir: process.cwd(), name: "pen-toolbar", exact2: process.env.EXACT_ROOT, args: ["test", process.argv[1]] }));
' "${1:-web}"
