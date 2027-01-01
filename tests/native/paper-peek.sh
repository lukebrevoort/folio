#!/usr/bin/env bash
# Test the production layer, without a device, real notebook or UIKit.
set -euo pipefail
cd "$(dirname "$0")/../.."
test "$(uname -s)" = Darwin
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
{
  echo 'import QuartzCore'
  sed -n '/^\/\/ BEGIN PaperPeek/,/^\/\/ END PaperPeek/p' modules/apple/FolioInk.swift
  cat <<'SWIFT'
@MainActor func checkPeek() {
    let surface = CALayer()
    surface.bounds = CGRect(x: 0, y: 0, width: 768, height: 1024)
    let peek = PaperPeek()
    for reduced in [false, true] {
        for left in [true, false] {
            for width: CGFloat in [17, 85, 128, 17] {
                peek.show(on: surface, leftEdge: left, width: width, title: "Page 2", reduced: reduced, scale: 2)
                let sheet = surface.sublayers!.first!
                precondition(surface.sublayers!.count == 1 && sheet.opacity == 1)
                precondition(sheet.frame.width == (reduced ? 104 : width))
                precondition(left ? sheet.frame.minX == 0 : sheet.frame.maxX == 768)
                precondition(sheet.animationKeys()?.isEmpty != false)
            }
            peek.dismiss(animated: !reduced)
            if reduced { precondition(surface.sublayers?.isEmpty != false) }
            else { precondition(surface.sublayers!.first!.animation(forKey: "return") != nil) }
            peek.dismiss(animated: false)
            precondition(surface.sublayers?.isEmpty != false)
        }
    }
    for reduced in [false, true] {
        for dx: CGFloat in [10, 63, 64, 91, 92, 150, 63] {
            peek.show(on: surface, leftEdge: false, width: dx * 0.85, title: "New page", creationReady: dx >= 64, reduced: reduced, scale: 2)
            let sheet = surface.sublayers!.first!
            let label = sheet.sublayers!.compactMap { $0 as? CATextLayer }.first!
            let expected = dx >= 64 ? "Release to add" : "New page"
            guard label.string as? String == expected else {
                print("FAIL", dx, label.string ?? "", "expected", expected)
                exit(1)
            }
            precondition(surface.bounds.contains(sheet.convert(label.frame, to: surface)))
        }
        peek.dismiss(animated: false)
    }
    print("PASS progressive edges, static reduced cue, return and interruption")
}
MainActor.assumeIsolated { checkPeek() }
SWIFT
} > "$d/main.swift"
xcrun swift "$d/main.swift"
