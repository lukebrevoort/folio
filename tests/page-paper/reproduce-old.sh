#!/usr/bin/env bash
# Optional historical control. Requires the original #38 commit locally.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
git archive 2cbe8c965f5583556afeec60903a706f18f875e9 Paper modules/apple Storage | tar -C "$scratch" -x
cd "$scratch"
store=Storage/Sources/FolioStorage/PageStore.swift
if [[ $(uname -s) == Linux ]]; then
  sed 's/^import Darwin$/import Glibc/' "$store" > PageStore.swift
  store=PageStore.swift
fi
cat > Red.swift <<'SWIFT'
import Foundation

@main struct Red {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("A"), b = root.appendingPathComponent("B")
        let first = try InkNotebook(directory: a), second = try InkNotebook(directory: b)
        try await first.resume(blank: Data([1]))
        try await second.resume(blank: Data([2]))
        let id = first.active!
        try PagePaper(directory: b).select("grid", page: id, in: first)
        precondition(PagePaper(directory: b).current(id) == "grid")
        let paper = PagePaper(directory: a)
        try await first.create(blank: Data([3]))
        try first.select(id)
        try paper.select("ruled", page: id, in: first)
        precondition(PagePaper(directory: a).current(id) == "ruled")
        print("RED reproduced foreign root write and stale A → B → A on 2cbe8c9")
    }
}
SWIFT
swiftc -swift-version 5 "$store" modules/apple/{InkNotebook,InkPages}.swift Paper/*.swift Red.swift -o red
./red
