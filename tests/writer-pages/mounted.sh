#!/usr/bin/env bash
# Apply the coordinator's mount in a disposable copy of Folio.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/tests"
cp -R app.contract app.ts app.json toolbar.contract pages-organizer.contract writer-pages.contract modules scripts organizer "$scratch/"
if [[ -d Viewport ]]; then cp -R Viewport "$scratch/"; fi
cp -R tests/native tests/bridge.test.mjs "$scratch/tests/"
root=$PWD
patch=$PWD/tests/writer-pages/mount.patch
cd "$scratch"
git apply --check "$patch"
git apply "$patch"
for script in scripts/{package-device,run-ios}.sh organizer/prepare.sh; do
  bash -n "$script"
  grep -q 'pages-organizer.contract.*writer-pages.contract' "$script"
done
bash scripts/check-exact.sh
bun -e '
import assert from "node:assert/strict";
import {answer} from "./app.ts";
const calls = [];
const native = {available:true, later:r=>{calls.push(r);return {ok:true}}};
const op = "openOrganizerPage";
const args = ["session", 5, "from", "to"];
const call = (a, n=native) => answer(op, a, null, null, n);
assert.equal((await call(args)).ok, true);
for (const a of [["",5,"from","to"], ["session",-1,"from","to"], ["session",1.5,"from","to"], ["session",5,"","to"], ["session",5,"from",""]])
  assert.equal((await call(a)).ok,false);
assert.equal((await answer("write",[op,"to"],null,null,native)).ok,false);
assert.deepEqual(calls,[{op,session:"session",revision:"5",source:"from",page:"to"}]);
assert.deepEqual(await call(args,{available:true,later:()=>({ok:false,error:"stale"})}),{ok:false,error:"stale"});
assert.equal((await call(args,{available:true,later:()=>{throw Error()}})).ok,false);
console.log("PASS scoped bridge once, malformed requests, generic write, host and transport refusals");
'
bash "$root/tests/writer-pages/run.sh" mounted "$scratch"
