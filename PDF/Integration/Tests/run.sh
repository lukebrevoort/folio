#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
bun test PDF/Integration/Tests/bridge.test.mjs tests/bridge.test.mjs
bash -n scripts/run-ios.sh
# Parse conditional sources on Linux. This cannot type-check Apple APIs.
swiftc -frontend -parse -target arm64-apple-ios17.0 modules/apple/*.swift PDF/Apple/*.swift \
    PDF/*.swift PDF/Export/*.swift PDF/Rendering/*.swift PDF/Library/*.swift Viewport/*.swift Navigation/*.swift Library/{NotebookOrganization,FilingVisit}.swift
for mode in -Onone -O; do
    echo "PDF primary writer $mode"
    bash PDF/Integration/Tests/compile.sh "$d/$mode" "$mode"
    python3 -B PDF/Integration/Tests/module.py "$d/$mode/connected" "$d/store$mode"
    bash PDF/Integration/Tests/compile.sh "$d/finger$mode" "$mode" simulator-policy
    python3 -B PDF/Integration/Tests/paper.py "$d/finger$mode/connected" "$d/area$mode"
done
