#!/usr/bin/env bash
# PencilKit requires a bundle identifier when creating a drawing on macOS.
set -euo pipefail
cd "$(dirname "$0")/../.."
d=$(mktemp -d)
trap 'rm -rf -- "$d"' EXIT
bundle="$d/Tips.app/Contents"
mkdir -p "$bundle/MacOS"
plutil -create xml1 "$bundle/Info.plist"
plutil -insert CFBundleIdentifier -string org.example.folioInkTips "$bundle/Info.plist"
plutil -insert CFBundleExecutable -string Tips "$bundle/Info.plist"
xcrun swiftc tests/native/ink-tips.swift -o "$bundle/MacOS/Tips"
"$bundle/MacOS/Tips"
