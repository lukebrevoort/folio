#!/usr/bin/env bash
# Run only with the pinned local tools and a private, preconfigured Exact cache.
set -euo pipefail
umask 077
here=$(cd "$(dirname "$0")" && pwd -P)
picker="$here/../../../Paper/picker.contract"
out=${1:?Pass a new private output directory}
test ! -e "$out"
mkdir -p "$out"
out=$(realpath "$out")
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout}"
test "$(git --no-optional-locks -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test "$(bun --version)" = 1.4.2
compiler=${COMPILER:-"$EXACT_ROOT/target/debug/contract"}
scratch=$(mktemp -d)
pid=
cleanup() {
  if [[ -n "$pid" ]]; then
    kill -INT "$pid" 2>/dev/null || :
    wait "$pid" || :
  fi
  rm -rf -- "$scratch"
}
trap cleanup EXIT

# Keep the dev server's static code identical on every cold start.
export EXACT_APP_DIR="$scratch/reopen"
mkdir "$EXACT_APP_DIR"
cd "$EXACT_APP_DIR"
read -r FOLIO_PORT PAPER_PORT < <(python3 - <<'PY'
import socket
with socket.socket() as app, socket.socket() as storage:
    for sock in (app, storage):
        sock.bind(("127.0.0.1", 0))
    print(app.getsockname()[1], storage.getsockname()[1])
PY
)
export FOLIO_PORT PAPER_PORT
cp "$picker" picker.contract
cp "$here/fixture.contract" app.contract
sed "s/__PORT__/$PAPER_PORT/g" "$here/fixture.ts" > app.ts
echo '{"name":"Reopen","id":"com.folio.reopen.fixture","app":{"name":"Reopen","id":"com.folio.reopen.fixture"}}' >app.json
sha256sum picker.contract app.contract "$here/fixture.ts"
EXACT_AGENT=1 EXACT_AGENT_PLATFORM=ios "$compiler" build app.contract --json --errors-only -o "$scratch/fixture.plan"

"$compiler" fmt --check app.contract
"$compiler" types app.contract -o app.contract.d.ts
bun --no-install "$EXACT_ROOT/node_modules/typescript/bin/tsc" --noEmit --strict --target ES2022 \
  --module ESNext --moduleResolution bundler --lib ES2022,DOM app.ts

bun --no-install -e '
  const { run } = await import(process.env.EXACT_ROOT + "/scripts/app-cli.mjs");
  process.exit(await run({dir:process.cwd(), name:"reopen", exact2:process.env.EXACT_ROOT,
    args:["dev", "--port", process.env.FOLIO_PORT]}))
' >"$out/compile.log" 2>&1 &
pid=$!
for _ in {1..180}; do
  if grep -q '^plan ready' "$out/compile.log"; then break; fi
  kill -0 "$pid" || break
  sleep 0.5
done
grep -q '^JS target: reopen built' "$out/compile.log" && grep -q '^plan ready' "$out/compile.log" || {
  tail -20 "$out/compile.log"; exit 1
}
python3 -Bu "$here/accept.py" "$out" | tee "$out/events.jsonl"
cmp "$picker" picker.contract
