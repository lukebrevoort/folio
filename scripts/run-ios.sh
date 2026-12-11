#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
exact=$(cd -- "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout.}" && pwd -P)
test "$(git -C "$exact" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test "$(uname -s)" = Darwin || { printf '%s\n' 'The Folio simulator requires macOS.' >&2; exit 1; }
test "$(bun --version)" = 1.4.2 || { printf '%s\n' 'Folio requires Bun 1.4.2.' >&2; exit 1; }
mode=${1:-}
case "$mode" in
  ''|--smoke|--demo|--build-only) ;;
  *) printf '%s\n' 'Usage: bash scripts/run-ios.sh [--smoke|--demo|--build-only]' >&2; exit 2 ;;
esac

# Exact snapshots Swift sources in modules/apple. Stage only authored inputs,
# reusing the merged PageStore implementation without another maintained copy.
stage="$root/.exact/folio-ios"
mkdir -p "$stage/modules/apple"
cp "$root/"{app.contract,toolbar.contract,app.json,app.ts} "$stage/"
cp "$root/modules/apple/"{FolioInk.swift,InkNotebook.swift,InkPages.swift} "$stage/modules/apple/"
cp "$root/Storage/Sources/FolioStorage/PageStore.swift" "$stage/modules/apple/"

capture=${FOLIO_CAPTURE_DIR:-}
if [[ -n $capture && ( $mode == --smoke || $mode == --demo ) ]]; then
  : "${EXACT_SIM:?Select a disposable iPad Simulator UUID for capture.}"
  mkdir -p "$capture"
  capture=$(cd -- "$capture" && pwd -P)
  for output in launch.png portrait.png landscape.png saved-ink.png folio-simulator.mp4; do
    if [[ -e "$capture/$output" || -L "$capture/$output" ]]; then
      printf 'Use a fresh capture directory; already exists: %s\n' "$capture/$output" >&2
      exit 1
    fi
  done
  # Capture the same app source under a separate identity to keep the ordinary
  # Folio data container out of launch frames, before the test resets its store.
  bun -e '
    import {readFileSync, writeFileSync} from "node:fs";
    const path = process.argv[1];
    const config = JSON.parse(readFileSync(path, "utf8"));
    config.id += ".syntheticdemo";
    config.app.id = config.id;
    writeFileSync(path, JSON.stringify(config));
  ' "$stage/app.json"
fi

cd -- "$stage"
export EXACT_ROOT="$exact" EXACT_APP_DIR="$stage" EXACT_FEEDBACK=0
if [[ $mode == --build-only ]]; then
  exec bun "$exact/host/apple/build.mjs" --ios --no-install --json "$stage"
fi
bun "$exact/host/apple/build.mjs" --ios --run "$stage"
if [[ $mode != --smoke && $mode != --demo ]]; then exit 0; fi

# Exact only accepts assertions in its .test.contract runner.
mkdir -p "$stage/.exact/folio-capture"
rm -f -- "$stage/.exact/folio-capture/"{portrait.png,landscape.png,saved-ink.png}
record_pid=
finish_capture() {
  status=$?
  trap - EXIT
  if [[ -n $record_pid ]]; then
    kill -INT "$record_pid" 2>/dev/null || true
    wait "$record_pid" 2>/dev/null || true
  fi
  if [[ -n $capture ]]; then
    xcrun simctl status_bar "$EXACT_SIM" clear >/dev/null 2>&1 || true
    for shot in portrait.png landscape.png saved-ink.png; do
      if [[ -s "$stage/.exact/folio-capture/$shot" ]]; then
        cp "$stage/.exact/folio-capture/$shot" "$capture/"
      fi
    done
    if [[ $status == 0 && $mode == --demo && ! -s "$capture/folio-simulator.mp4" ]]; then
      printf '%s\n' 'Simulator assertions passed, but the recording is missing.' >&2
      exit 1
    fi
  fi
  exit "$status"
}
if [[ -n $capture ]]; then
  trap finish_capture EXIT
  # Use only synthetic notebook data on the disposable Simulator.
  if ! xcrun simctl status_bar "$EXACT_SIM" override --time '9:41' --dataNetwork wifi \
    --wifiMode active --wifiBars 3 --operatorName '' --batteryState discharging --batteryLevel 100; then
    printf '%s\n' 'Simulator status-bar formatting failed; continuing with app verification.' >&2
  fi
  if ! xcrun simctl io "$EXACT_SIM" screenshot "$capture/launch.png"; then
    printf '%s\n' 'Launch screenshot failed; continuing with app verification.' >&2
  fi
  if [[ $mode == --demo ]]; then
    xcrun simctl io "$EXACT_SIM" recordVideo --codec=h264 "$capture/folio-simulator.mp4" &
    record_pid=$!
  fi
fi

cp "$root/tests/native/mount.test.contract" "$stage/"
bun "$exact/scripts/agent.mjs" ios --app "$stage" \
  --storage folio-mount-check --reset-storage --test "$stage/mount.test.contract"
if [[ $mode == --demo ]]; then
  bash "$root/scripts/check-ipad-ink.sh"
fi
