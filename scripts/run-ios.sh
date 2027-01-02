#!/usr/bin/env bash
set -euo pipefail

mode=${1-}
case "$#:$mode" in
  0:|1:--smoke|1:--demo|1:--build-only) ;;
  2:--ipad)
    [[ $2 =~ ^([[:xdigit:]]{8}-[[:xdigit:]]{16}|[[:xdigit:]]{40})$ ]] ||
      { echo 'Supply one physical iPad hardware UDID.' >&2; exit 2; }
    # Require Exact's normal development selection. Never inspect override values.
    if [[ -n ${EXACT_PROFILE+x} || -n ${EXACT_IDENTITY+x} ||
          -n ${EXACT_AGENT_STORAGE+x} || -n ${SIMCTL_CHILD_EXACT_AGENT_STORAGE+x} ]]; then
      echo 'Remove signing and storage overrides before a direct demo.' >&2; exit 2
    fi
    umask 077 ;;
  *) printf '%s\n' 'Usage: bash scripts/run-ios.sh [--ipad HARDWARE_UDID|--smoke|--demo|--build-only]' >&2; exit 2 ;;
esac

runner=${BASH_SOURCE[0]}
[[ $runner == */* ]] || runner="./$runner"
root=$(cd -- "${runner%/*}/.." && pwd -P)
# Keep the resource guard for both native builds. Even build-only can probe a Simulator.
python3 -I -B "$root/verification/simulator_host.py"
exact=$(cd -- "${EXACT_ROOT:?Set EXACT_ROOT to the pinned Exact checkout.}" && pwd -P)
test "$(git -C "$exact" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
test "$(uname -s)" = Darwin || { printf '%s\n' 'Folio native builds require macOS.' >&2; exit 1; }
test "$(bun --version)" = 1.4.2 || { printf '%s\n' 'Folio requires Bun 1.4.2.' >&2; exit 1; }

# Exact snapshots Swift sources in modules/apple. Stage only authored inputs,
# reusing the merged PageStore implementation without another maintained copy.
if [[ $mode == --ipad ]]; then
  for repo in "$root" "$exact"; do
    changes=$(git -C "$repo" status --porcelain)
    [[ -z $changes ]] || { echo 'Use clean Folio and Exact checkouts.' >&2; exit 1; }
  done
  work=$(mktemp -d "${TMPDIR:-/tmp}/folio-ipad.XXXXXXXX")
  stage="$work/folio-ipad"
else
  stage="$root/.exact/folio-ios"
fi
mkdir -p "$stage/modules/apple" "$stage/assets" "$stage/Library"
cp "$root/Board/"*.swift "$stage/modules/apple/"
cp "$root/Library/fileNotebook.ts" "$stage/Library/"
cp "$root/Library/"{NotebookOrganization,FilingVisit}.swift "$stage/modules/apple/"
cp "$root/"{app.contract,toolbar.contract,saved-library.contract,lasso.contract,app.json,app.ts,lasso.ts} "$stage/"
cp "$root/assets/folio-app-icon.png" "$stage/assets/"
cp "$root/modules/apple/"{FolioInk.swift,InkNotebook.swift,InkPages.swift,InkLasso.swift,LassoGeometry.swift} "$stage/modules/apple/"
cp "$root/Navigation/"{NotebookRoutes,OriginalPageTurns,SavedShelf,WriterNavigation}.swift "$stage/modules/apple/"
cp "$root/Viewport/"{PageSwipe,PaperViewport}.swift "$stage/modules/apple/"
cp "$root/PDF/"{Geometry,Import,PageTurns,Quartz}.swift "$stage/modules/apple/"
cp "$root/Pages/PageSelection.swift" "$root/PDF/Library/PDFLibrary.swift" "$stage/modules/apple/"
cp "$root/PDF/Export/"{PDFExport,PDFExportHost,SelectedPDFGrant,AnnotatedPDF,PDFCopyPicker}.swift "$stage/modules/apple/"
cp "$root/Paper/"{NotebookPaper,PaperPattern}.swift "$root/Paper/Apple/WriterPaper.swift" "$stage/modules/apple/"
cp "$root/Thumbnails/Scheduling/ThumbnailScheduler.swift" "$stage/modules/apple/"
cp "$root/Thumbnails/"{CommittedThumbnail,ThumbnailImage}.swift "$root/Thumbnails/Apple/OrganizerPreview.swift" "$stage/modules/apple/"
cp "$root/PDF/Rendering/"{Underlay,PDFKitRenderer}.swift "$stage/modules/apple/"
cp "$root/PDF/Apple/"{PDFPicker,PDFPaper}.swift "$stage/modules/apple/"
cp "$root/Storage/Sources/FolioStorage/PageStore.swift" "$stage/modules/apple/"

if [[ $mode == --ipad ]]; then
  export EXACT_ROOT="$exact" EXACT_APP_DIR="$stage" EXACT_FEEDBACK=0
  exec python3 -I -B "$root/scripts/ipad.py" "$2"
fi

capture=${FOLIO_CAPTURE_DIR:-}
if [[ -n $capture && ( $mode == --smoke || $mode == --demo ) ]]; then
  : "${EXACT_SIM:?Select a disposable iPad Simulator UUID for capture.}"
  mkdir -p "$capture"
  capture=$(cd -- "$capture" && pwd -P)
  for output in launch.png mounted.png portrait.png landscape.png saved-ink.png folio-simulator.mp4; do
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

# Retain screenshots and video even if an app check or the platform touch runner fails.
mkdir -p "$stage/.exact/folio-capture"
rm -f -- "$stage/.exact/folio-capture/"{mounted.png,portrait.png,landscape.png,saved-ink.png}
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
    for shot in mounted.png portrait.png landscape.png saved-ink.png; do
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

# The pinned authored runner starts XCTest for any app with native views.
# Use the Exact agent carrier for the read-only native-state probe and the
# Contract controls. Rotation can also start XCTest, so only the authored
# native tests request it. Ink still needs real Simulator touch below.
replies=$(bun "$exact/scripts/agent.mjs" ios --app "$stage" --json --touch agent \
  --storage folio-mount-check --reset-storage \
  'clock data' 'clock until state writing.canvasMounted == true within 5000' \
  'state writing' 'screenshot ".exact/folio-capture/mounted.png"' \
  'tap new-page' 'clock data' 'clock until state activeTitle == "Page 2" within 5000' \
  'clock until state writing.canvasMounted == true within 5000' 'state writing' \
  'tap pages' 'tap "Page 1"' 'clock data' 'clock until state activeTitle == "Page 1" within 5000' \
  'clock until state writing.canvasMounted == true within 5000' 'state writing') || {
  status=$?
  printf '%s\n' "$replies" >&2
  exit "$status"
}
printf '%s\n' "$replies" | jq -es '
  [ .[] | objects | select(has("canvasMounted")) | {
    canvasMounted, pen: .tool.color,
    page: (.active as $active | [.pages[] | select(.id == $active) | .title] | first)
  }] as $snapshots
  | if ($snapshots | length) == 3
      and ($snapshots | all(.canvasMounted == true and (.pen | type) == "string"))
      and ($snapshots | map(.page)) == ["Page 1", "Page 2", "Page 1"]
    then {verified: "attached PencilKit canvas and Exact page controls", snapshots: $snapshots}
    else error("Expected attached PencilKit canvas and Page 1 → 2 → 1, observed \($snapshots | tojson)")
    end
'
if [[ $mode == --demo ]]; then
  bash "$root/scripts/check-ipad-ink.sh"
fi
