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
export EXACT_APP_DIR="$scratch/paper-controls"
mkdir "$EXACT_APP_DIR"
cp "$root/tests/paper-controls/"{app.contract,app.json} "$root/Paper/picker.contract" \
  "$root/writing-chrome.contract" "$EXACT_APP_DIR/"

# Read the compiler and its dependencies from a single locked build. Honor
# CARGO_TARGET_DIR without assuming the default target or reusing stale rlibs.
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$scratch/target}"
if [[ "$CARGO_TARGET_DIR" != /* ]]; then CARGO_TARGET_DIR="$PWD/$CARGO_TARGET_DIR"; fi
(cd "$EXACT_ROOT" && cargo +1.100.1 build --locked -p contract --bin contract \
  --message-format=json) > "$scratch/build.jsonl"
cd "$scratch"
bun -e '
  const dirs = new Set(), libs = new Map();
  let compiler;
  for await (const line of console) {
    if (!line.trim()) continue;
    const event = JSON.parse(line);
    if (event.reason !== "compiler-artifact") continue;
    if (event.target.name === "contract" && event.executable) compiler = event.executable;
    for (const path of event.filenames) {
      dirs.add(path.slice(0, path.lastIndexOf("/")));
      if (path.endsWith(".rlib")) libs.set(event.target.name, path);
    }
  }
  if (!compiler) throw Error("missing compiler");
  await Bun.write("compiler", compiler);
  for (const dir of dirs) console.log("-Ldependency=" + dir);
  for (const name of ["exact_plan", "exact_kernel", "exact_runner"]) {
    if (!libs.has(name)) throw Error(name);
    console.log("--extern=" + name + "=" + libs.get(name));
  }
' < build.jsonl > args
"$(cat compiler)" build "$EXACT_APP_DIR/app.contract" --json --errors-only -o app.plan
# Stress longer names in the temporary fixture only, with the same layout.
sed -e 's/"Blank"/"Unlined paper"/g' -e 's/"Ruled"/"Wide ruled"/g' \
    -e 's/"Grid"/"Quadrille"/g' -e 's/"Dots"/"Dot grid"/g' \
    "$root/Paper/picker.contract" > "$EXACT_APP_DIR/picker.contract"
"$(cat compiler)" build "$EXACT_APP_DIR/app.contract" --json --errors-only -o expanded.plan
rustc +1.100.1 --edition 2024 "$root/tests/paper-controls/check.rs" @args -o check
./check
