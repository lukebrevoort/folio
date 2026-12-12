#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
mkdir -p "$d/modules/apple" "$d/scripts"
cp modules/apple/FolioInk.swift "$d/modules/apple/"
cp scripts/{package-device,run-ios}.sh "$d/scripts/"
patch=$PWD/tests/writing-feedback/mount.diff
(cd "$d"; git apply "$patch"; bash -n scripts/package-device.sh; bash -n scripts/run-ios.sh)
swiftc -frontend -parse -target arm64-apple-ios17.0 "$d/modules/apple/FolioInk.swift" feedback/native/*.swift
cat >"$d/Mount.swift" <<'SWIFT'
final class InkSurface {}
@MainActor final class Mount {
    let feedback: WritingFeedback
    var confirmedFeedbackPath = FeedbackPath()
    init(_ feedback: WritingFeedback) { self.feedback = feedback }
    private weak var surface: InkSurface?
    func canvasChanged() {}
SWIFT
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
