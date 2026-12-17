#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "$0")/../.."
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
export EXACT_ROOT=$(cd "$EXACT_ROOT" && pwd -P)
test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test -z "$(git -C "$EXACT_ROOT" status --porcelain)"
test "$(bun --version)" = 1.4.2
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
(
  cd "$EXACT_ROOT"
  cargo +1.100.1 build --locked --lib -p contract -p exact-runner -p exact-kernel -p exact-js-value \
    --target-dir "$EXACT_ROOT/target" --message-format=json > "$scratch/build.jsonl"
)
libs=$EXACT_ROOT/target/debug
deps=()
while IFS= read -r dir; do deps+=(-L "dependency=$dir"); done < <(
  bun -e '
    const dirs = new Set();
    for await (const line of console) {
      if (!line) continue;
      const event = JSON.parse(line);
      if (event.reason === "compiler-artifact")
        for (const file of event.filenames) dirs.add(file.slice(0, file.lastIndexOf("/")));
    }
    for (const dir of dirs) console.log(dir);
  ' < "$scratch/build.jsonl"
)
rustc +1.100.1 --edition 2024 --test "tests/writer-pages/${1:-check}.rs" \
  "${deps[@]}" --extern "contract=$libs/libcontract.rlib" \
  --extern "exact_runner=$libs/libexact_runner.rlib" --extern "exact_kernel=$libs/libexact_kernel.rlib" \
  --extern "exact_js_value=$libs/libexact_js_value.rlib" -o "$scratch/check"
if [[ ${1:-} == decode ]]; then
  bash tests/writer-pages/navigation.sh "$scratch/native.json"
  STATE_DIR="$scratch" bun -e '
    import {answer} from "./app.ts";
    import assert from "node:assert/strict";
    const dir = process.env.STATE_DIR;
    const native = await Bun.file(dir+"/native.json").json();
    const bridge = {available:true,watch:t=>assert.equal(t,"writing"),later:r=>{
      assert.deepEqual(r,{op:"state"}); return native;
    }};
    for (const [kind,host] of [["online",bridge],["offline",null],["failed",{...bridge,later:()=>{throw Error()}}]]) {
      const state = await answer("writingState",["ios"],null,null,host);
      assert.equal(state.ready,kind==="online");
      if (state.ready) {
        assert.ok(state.pageSession && state.pageRevision > 0);
        assert.deepEqual(state,native);
      }
      else {
        assert.equal(state.pageSession,"");
        assert.equal(state.pageRevision,0);
      }
      await Bun.write(dir+"/"+kind+".json",JSON.stringify(state));
    }
  '
  "$scratch/check" --nocapture
  exit
fi
if [[ ${1:-} == mounted ]]; then
  cp "$2/"{app.contract,app.ts,app.json,toolbar.contract,writer-pages.contract,pages-organizer.contract} "$scratch/"
  cp -R "$2/modules" "$scratch/"
  if [[ -d $2/Viewport ]]; then cp -R "$2/Viewport" "$scratch/"; fi
  EXACT_AGENT=1 EXACT_AGENT_PLATFORM=ios "$scratch/check"
  exit
fi
cp writer-pages.contract pages-organizer.contract tests/writer-pages/app.contract "$scratch/"
"$scratch/check"
