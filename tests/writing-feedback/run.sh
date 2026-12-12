#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
mkdir -p "$d/modules/apple" "$d/scripts" "$d/tests"
cp app.contract app.ts app.json toolbar.contract "$d/"
bash scripts/stage-viewport.sh "$d"
cp tests/bridge.test.mjs "$d/tests/"
cp tests/writing-feedback/bridge.test.mjs.in "$d/tests/feedback.test.mjs"
cp modules/apple/FolioInk.swift "$d/modules/apple/"
cp scripts/{package-device,run-ios}.sh "$d/scripts/"
patch=$PWD/tests/writing-feedback/mount.diff
(cd "$d"; git apply "$patch"; bash -n scripts/package-device.sh; bash -n scripts/run-ios.sh)
if [[ -n ${EXACT_ROOT:-} ]]; then
  test "$(git -C "$EXACT_ROOT" rev-parse HEAD)" = 26396c4acb2ac22328b0f72f84af28f460e73c75
  "$EXACT_ROOT/target/debug/contract" build "$d/app.contract" --json --errors-only -o "$d/plan"
  test -s "$d/plan"
  (cd "$d" && bun test tests/bridge.test.mjs tests/feedback.test.mjs)
fi
swiftc -frontend -parse -target arm64-apple-ios17.0 "$d/modules/apple/FolioInk.swift" feedback/native/*.swift
cat >"$d/Mount.swift" <<'SWIFT'
final class InkSurface {}
@MainActor final class Mount {
    let feedback: WritingFeedback
    var confirmedFeedbackPath = FeedbackPath()
    var closed = false
    init(_ feedback: WritingFeedback) { self.feedback = feedback }
    private weak var surface: InkSurface?
    func canvasChanged() {}
SWIFT
sed -n '/@MainActor func updateFeedback(/,/^    }/p' "$d/modules/apple/FolioInk.swift" >>"$d/Mount.swift"
sed -n '/fileprivate func attach(/,/fileprivate func selected(/p' "$d/modules/apple/FolioInk.swift" |
  sed '$d; /@MainActor/d; s/fileprivate func/func/' >>"$d/Mount.swift"
echo '}' >>"$d/Mount.swift"

store=Storage/Sources/FolioStorage/PageStore.swift
if [[ $(uname -s) == Linux ]]; then
  sed 's/^import Darwin$/import Glibc/' "$store" > "$d/PageStore.swift"
  store="$d/PageStore.swift"
fi
swiftc -swift-version 5 -warnings-as-errors -module-cache-path "$d/modules" "$store" \
  modules/apple/{InkPages,InkNotebook}.swift feedback/native/{SelectionFeedback,WritingFeedback}.swift \
  tests/writing-feedback/Check.swift "$d/Mount.swift" -o "$d/check"
"$d/check"
