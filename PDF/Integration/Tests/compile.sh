#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
test "$(uname -s)" = Linux
out=${1:?Supply a fresh temporary output directory}
mode=${2:--Onone}
mkdir -p "$out"
sed 's/^import Darwin$/import Glibc/' Storage/Sources/FolioStorage/PageStore.swift > "$out/PageStore.swift"
# Reuse the Linux view types, adding the PDF surface's drawing and window
# interfaces. All substitutions are confined to the disposable test build.
sed -e 's/class UIView {/class UIView: LinuxView {/' \
    -e 's/var window: Bool?/var window: NSObject?/' -e 's/window = true/window = NSObject()/' \
    -e '/^    init(frame: CGRect) {/i\    override convenience init() { self.init(frame: .zero) }' \
    tests/lasso/LinuxHost.swift > "$out/LinuxHost.swift"
sed -e '/^#if os(iOS)$/d' -e '/^import UIKit$/d' -e '/^import PencilKit$/d' -e '$d' \
    PDF/Apple/PDFPaper.swift > "$out/PDFPaper.swift"
# Use the actual slot and UIKit view binding. Only rasterization and image
# storage are supplied by Linux. Keep the test-only drain in the same file.
{
  cat Thumbnails/CommittedThumbnail.swift Thumbnails/Scheduling/ThumbnailScheduler.swift
  sed -n '/^@MainActor$/,/^#endif$/{ /^#endif$/!p; }' Thumbnails/ThumbnailImage.swift
  cat Thumbnails/Tests/LinuxTiles.swift
} > "$out/Thumbnails.swift"
# Record the original Core Graphics calls against a Linux display double.
sed -e '/^#if canImport(CoreGraphics)$/d' -e '/^import CoreGraphics$/d' -e '$d' \
    Paper/PaperPattern.swift > "$out/PaperPattern.swift"
# Select the existing finger policy as in Navigation/Tests/Linux/compile.sh.
source=modules/apple/FolioInk.swift
grep -qx '#if os(iOS)' <(head -1 "$source")
grep -q '^    #if canImport(PDFKit)$' "$source"
case "${3:-device-policy}" in
  simulator-policy)
    test "$(grep -c 'targetEnvironment(simulator)' "$source")" = 1
    sed 's/^        #if targetEnvironment(simulator)$/        #if true/' "$source" > "$out/simulator-policy.swift"
    source="$out/simulator-policy.swift" ;;
  device-policy) ;;
  *) exit 2 ;;
esac
{
  echo 'import Foundation'
  sed -n '/^final class FolioInkModule:/,/^#else$/{ /^#else$/!p; }' "$source" |
    sed -e 's/#if canImport(PDFKit)$/#if true/' -e 's/#if canImport(UIKit) && canImport(PDFKit)$/#if true/'
  cat Navigation/Tests/Linux/Drain.swift
  # Draw before reporting state. The standard synthetic gesture resets a
  # unit-sized sheet, so restore the actual PDF canvas dimensions afterward.
  sed -e '/^        switch request\["fixture"\]/i\        if let response = TestPattern.update(instance?.view, request) { await module.drainFixtureQueue(); return response }' \
      -e '/^        switch request\["fixture"\]/i\        if let response = try await TestTiles.update(module, request) { return response }' \
      -e '/^        switch request\["fixture"\]/i\        if let response = await TestDisplay.update(instance?.view, request) { return response }' \
      -e '/^            swipe(canvas, request\["mode"\]/i\            let size = canvas.contentSize, scale = canvas.zoomScale' \
      -e '/^            swipe(canvas, request\["mode"\]/a\            canvas.contentSize = size; canvas.zoomScale = scale' \
      -e '/^        switch request\["fixture"\]/i\        if let response = TestExport.update(instance, request) { return response }' \
      Navigation/Tests/Linux/Probe.swift
} > "$out/Writer.swift"
swiftc -swift-version 5 -D NAVIGATION_TEST -j 1 -warnings-as-errors "$mode" -module-cache-path "$out/cache" \
  "$out/PageStore.swift" modules/apple/{InkPages,InkNotebook,InkLasso,LassoGeometry}.swift \
  Viewport/{PageSwipe,PaperViewport}.swift Navigation/*.swift Library/{NotebookOrganization,FilingVisit}.swift PDF/*.swift PDF/Library/*.swift Pages/PageSelection.swift \
  PDF/Tests/TestReader.swift PDF/Rendering/*.swift PDF/Integration/Tests/{LinuxPicker,LinuxPaper,LinuxExport}.swift PDF/Export/{PDFExport,PDFExportHost,SelectedPDFGrant}.swift \
  tests/lasso/Marks.swift "$out/LinuxHost.swift" "$out/PDFPaper.swift" Navigation/Tests/Linux/Host.swift \
  Paper/NotebookPaper.swift "$out/PaperPattern.swift" Paper/{Apple/WriterPaper,Tests/Display}.swift \
  Thumbnails/Apple/OrganizerPreview.swift "$out/Thumbnails.swift" "$out/Writer.swift" -o "$out/connected"
