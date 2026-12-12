#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
EXACT_ROOT=$(cd -- "$EXACT_ROOT" && pwd -P)
export EXACT_ROOT
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test "$(bun --version)" = 1.4.2
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
export EXACT_APP_DIR="$scratch/paper-picker"
mkdir "$EXACT_APP_DIR"
cp "$root/tests/paper-picker/"{app.contract,app.json,app.test.contract} "$root/Paper/picker.contract" "$EXACT_APP_DIR/"
mkdir -p "$EXACT_APP_DIR/modules/apple"
cp "$root/tests/paper/modules/apple/PaperSample.swift" "$root/Paper/Paper.swift" "$EXACT_APP_DIR/modules/apple/"

cd "$EXACT_ROOT"
cargo +1.100.1 build --locked -p contract --bin contract --target-dir "$EXACT_ROOT/target" --message-format=json > "$scratch/build.jsonl"
compiler="$EXACT_ROOT/target/debug/contract"
"$compiler" build "$EXACT_APP_DIR/app.contract" --json --errors-only -o "$scratch/app.plan"
"$compiler" test "$EXACT_APP_DIR/app.test.contract" > "$scratch/tests.json"

case "${1:-portable}" in
  portable)
    # Resolve only the libraries emitted by this locked build, including on
    # machines with multiple toolchains and stale artifacts in target/.
    cd "$scratch"
    bun -e '
      const dirs = new Set(), libs = new Map();
      for await (const line of console) {
        if (!line.trim()) continue;
        const event = JSON.parse(line);
        if (event.reason !== "compiler-artifact") continue;
        for (const path of event.filenames) {
          dirs.add(path.slice(0, path.lastIndexOf("/")));
          if (path.endsWith(".rlib")) libs.set(event.target.name, path);
        }
      }
      for (const dir of dirs) console.log("-Ldependency=" + dir);
      for (const name of ["exact_plan", "exact_kernel", "exact_runner", "serde_json"]) {
        if (!libs.has(name)) throw Error(name);
        console.log("--extern=" + name + "=" + libs.get(name));
      }
    ' < build.jsonl > args
    rustc +1.100.1 --edition 2024 "$root/tests/paper-picker/replay.rs" @args -o replay
    ./replay
    ;;
  ios)
    cd "$EXACT_APP_DIR"
    bun -e '
      const { run } = await import(`${process.env.EXACT_ROOT}/scripts/app-cli.mjs`);
      process.exit(await run({ dir: process.cwd(), name: "paper-picker", exact2: process.env.EXACT_ROOT, args: ["test", process.argv[1]] }));
    ' "$1"
    ;;
  *) echo "Usage: bash tests/paper-picker/run.sh [portable|ios]" >&2; exit 2 ;;
esac
