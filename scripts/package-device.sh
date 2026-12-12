#!/usr/bin/env bash
# Run from a clean Folio checkout with device dependencies already provisioned.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${EXACT_ROOT:?Set EXACT_ROOT to the pinned upstream checkout}"
: "${EXACT_VERSION:?Set the marketing version}"
: "${EXACT_BUILD_NUMBER:?Set the numeric build number}"
exact=$(cd "$EXACT_ROOT" && pwd -P)
pin=26396c4acb2ac22328b0f72f84af28f460e73c75
[[ $(git -C "$exact" rev-parse HEAD) == "$pin" ]] || { echo "Wrong Exact revision" >&2; exit 1; }
[[ $(uname -s) == Darwin && $(bun --version) == 1.4.2 ]] || { echo "Requires macOS and Bun 1.4.2" >&2; exit 1; }
[[ -z $(git status --porcelain) ]] || { echo "Use a clean Folio checkout" >&2; exit 1; }
out=$(mktemp -d "${TMPDIR:-/tmp}/folio-device.XXXXXXXX")
out=$(cd "$out" && pwd -P)
stage="$out/source"
mkdir -p "$stage/modules/apple" "$stage/assets"
cp app.contract toolbar.contract app.ts app.json "$stage/"
cp assets/folio-app-icon.png "$stage/assets/"
cp modules/apple/{FolioInk,InkNotebook,InkPages}.swift Storage/Sources/FolioStorage/PageStore.swift "$stage/modules/apple/"
bash scripts/stage-viewport.sh "$stage"
echo "Private build directory: $out"
printf 'folio=%s\nexact=%s\n' "$(git rev-parse HEAD)" "$pin" | tee "$out/revisions.txt"
export HERMES_LEAN_SYS_MIRROR=https://github.com/expo/ibex2/releases/download
export EXACT_ROOT="$exact" EXACT_APP_DIR="$stage" EXACT_FEEDBACK=0
checker="$PWD/scripts/check-device-ipa.py"
cd "$stage"
bun "$exact/host/apple/build.mjs" --device --archive "$out/Folio.ipa" --unsigned --json "$stage"
python3 "$checker" "$out/Folio.ipa" "$EXACT_VERSION" "$EXACT_BUILD_NUMBER" | tee "$out/preflight.json"
