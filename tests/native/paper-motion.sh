#!/usr/bin/env bash
# Exercise the actual key used by InkSurface against QuartzCore on macOS.
set -euo pipefail
cd "$(dirname "$0")/../.."
test "$(uname -s)" = Darwin
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
{
  echo 'import QuartzCore'
  sed -n 's/^    private static let motionKey = /let motionKey = /p' modules/apple/FolioInk.swift
  cat <<'SWIFT'
let layer = CALayer()
for kind in [CATransitionType.push, .fade] {
    let animation = CATransition()
    animation.type = kind
    animation.duration = 0.235
    layer.add(animation, forKey: motionKey)
    guard layer.animationKeys()?.count == 1 else { fatalError("Missing transition") }
    layer.removeAnimation(forKey: motionKey)
    if layer.animationKeys()?.isEmpty == false {
        print("FAIL interrupted paper transition still visible")
        exit(1)
    }
}
print("PASS paper turn and Fit interrupted immediately")
SWIFT
} > "$d/main.swift"
xcrun swift "$d/main.swift"
