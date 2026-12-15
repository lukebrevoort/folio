import Foundation

private let a = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
private let b = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
private let old = Data(" [1]".utf8)
private let latest = Data("[2,3]".utf8)
private func valid(_ bytes: Data) -> Bool {
    (try? JSONDecoder().decode([Int].self, from: bytes)) != nil
}

private func check(_ condition: Bool) { precondition(condition) }
private func refuse<T>(_ action: () async throws -> T) async {
    do {
        _ = try await action()
        fatalError("unexpected success")
    } catch {}
}

@main
struct Check {
    static func concurrent(_ root: URL) async throws {
        let session = try RevisionPreview(scratch: root, valid: valid)
        try await session.seed(a, first: old, second: latest)
        let request = try await session.preview(page: a, revision: 0)
        async let one = attempt(session, request)
        async let two = attempt(session, request)
        let winners = try await [one, two].filter { $0 }
        let after = try await session.preview(page: a, revision: 1)
        check(winners.count == 1 && after.current.revision == 2 && after.source.ink == latest)
        print("PASS competing restores produce one winner and one stale refusal")
    }

    static func attempt(_ session: RevisionPreview, _ preview: RevisionPreview.Preview) async throws -> Bool {
        do {
            _ = try await session.restore(preview, on: a)
            return true
        } catch RevisionPreview.Failure.stale { return false }
    }

    static func fileLimit(_ root: URL) async throws {
        let session = try RevisionPreview(scratch: root, valid: valid)
        let file = root.appendingPathComponent(a.uuidString + ".folio-page")
        try await session.seed(a, first: old, second: latest)
        let request = try await session.preview(page: a, revision: 0)
        let invalid = Data(repeating: 0, count: 2_097_152)
        try invalid.write(to: file)
        do {
            _ = try await session.preview(page: a, revision: 0)
            fatalError("accepted invalid envelope")
        } catch is DecodingError {} // At the cap, the decoder sees the malformed input.
        let oversized = invalid + Data([0])
        try oversized.write(to: file)
        try await limited { try await session.preview(page: a, revision: 0) }
        try await limited { try await session.restore(request, on: a) }
        check(try Data(contentsOf: file) == oversized)
        print("PASS exact file cap reaches decoder, cap plus one rejected before preview and restore")
    }

    static func limited<T>(_ action: () async throws -> T) async throws {
        do {
            _ = try await action()
            fatalError("budget bypassed")
        } catch RevisionPreview.Failure.limit {}
    }

    static func countLimit(_ root: URL) async throws {
        let session = try RevisionPreview(scratch: root, valid: valid)
        let file = root.appendingPathComponent(a.uuidString + ".folio-page")
        try await session.seed(a, first: old, second: latest)
        for head in 1..<32 {
            let request = try await session.preview(page: a, revision: UInt64(head - 1))
            let result = try await session.restore(request, on: a)
            check(result.revision == head + 1)
        }
        let before = try Data(contentsOf: file)
        let request = try await session.preview(page: a, revision: 31)
        let estimate = try session.estimate(for: request)
        check(estimate.minimumEntries == 1 && estimate.minimumBytes == 0)
        try await limited { try await session.restore(request, on: a) }
        for i in 0..<32 {
            let kept = try await session.preview(page: a, revision: UInt64(i))
            check(kept.source.ink == (i % 2 == 0 ? old : latest) && kept.current.revision == 32)
        }
        check(try Data(contentsOf: file) == before)
        print("PASS 32 prior revisions accepted, 33 refused with all history intact")
    }

    static func byteLimit(_ root: URL) async throws {
        let session = try RevisionPreview(scratch: root, valid: valid)
        let file = root.appendingPathComponent(a.uuidString + ".folio-page")
        for extra in 0...1 {
            let id = extra == 0 ? b : a
            let large = Data(repeating: 32, count: 1_048_576 - 2 * old.count - latest.count + extra) + latest
            try await session.seed(id, first: old, second: large)
            let request = try await session.preview(page: id, revision: 0)
            let estimate = try session.estimate(for: request)
            check(estimate.minimumEntries == 0 && estimate.minimumBytes == extra)
            if extra == 0 {
                check(try await session.restore(request, on: id).revision == 2)
                check(try await session.preview(page: id, revision: 1).source.ink == large)
            } else {
                let before = try Data(contentsOf: file)
                try await limited { try await session.restore(request, on: id) }
                check(try Data(contentsOf: file) == before)
            }
        }
        print("PASS 1048576 logical bytes accepted, one more refused without replacement")
    }

    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent(a.uuidString + ".folio-page")
        try await concurrent(root.appendingPathComponent("race"))
        try await fileLimit(root.appendingPathComponent("file"))
        try await countLimit(root.appendingPathComponent("count"))
        try await byteLimit(root.appendingPathComponent("bytes"))
        let (prior, restored) = try await exercise(root, file)
        let committed = try Data(contentsOf: file)
        let session = try RevisionPreview(scratch: root, valid: valid)
        let retained = try await session.preview(page: a, revision: 1)
        check(retained.source.ink == latest && retained.current == restored)
        check(try await session.preview(page: a, revision: 0).source.ink == old)
        await refuse { try await session.restore(prior, on: a) }
        let identical = try await session.preview(page: a, revision: 0)
        await refuse { try await session.restore(identical, on: a) }
        check(try Data(contentsOf: file) == committed)
        print("PASS reopen retains both prior revisions, refuses old session and identical restore")

        // Damage the inner payload while keeping both enclosing plists decodable.
        var outer = try PropertyListSerialization.propertyList(from: committed, format: nil) as! [String: Any]
        var inner = try PropertyListSerialization.propertyList(from: outer["ink"] as! Data, format: nil) as! [String: Any]
        var payload = inner["payload"] as! Data
        let range = payload.range(of: old)!
        payload.replaceSubrange(range, with: Data(" [9]".utf8))
        inner["payload"] = payload
        outer["ink"] = try PropertyListSerialization.data(fromPropertyList: inner, format: .binary, options: 0)
        let damaged = try PropertyListSerialization.data(fromPropertyList: outer, format: .binary, options: 0)
        try damaged.write(to: file, options: .atomic)
        await refuse { try await session.preview(page: a, revision: 1) }
        await refuse { try await session.restore(retained, on: a) }
        check(try Data(contentsOf: file) == damaged)
        print("PASS corruption and same-revision divergence refused without rewriting")
        try committed.write(to: file, options: .atomic)
        let back = try await session.restore(retained, on: a)
        check(back.ink == latest && back.revision > restored.revision)
        check(try await session.preview(page: a, revision: restored.revision).source == restored)
        let final = try Data(contentsOf: file)
        // The original source differs from the head again. A no-op guard cannot mask replay.
        await refuse { try await session.restore(identical, on: a) }
        check(try Data(contentsOf: file) == final)
        print("PASS restoring the retained state appends again without losing the first restore")
    }

    static func exercise(_ root: URL, _ file: URL) async throws -> (RevisionPreview.Preview, RevisionPreview.Entry) {
        let session = try RevisionPreview(scratch: root, valid: valid)
        await refuse { try RevisionPreview(scratch: root, valid: valid) }
        await refuse { try await session.seed(a, first: Data([0]), second: latest) }
        check(!FileManager.default.fileExists(atPath: file.path))
        try await session.seed(a, first: old, second: latest)
        try await session.seed(b, first: old, second: latest)
        let other = root.appendingPathComponent(b.uuidString + ".folio-page")
        let savedB = try Data(contentsOf: other)
        let original = try Data(contentsOf: file)
        let preview = try await session.preview(page: a, revision: 0)
        check(preview.source.ink == old && preview.current.ink == latest && preview.current.revision == 1)
        await refuse { try await session.preview(page: a, revision: 1) }
        await refuse { try await session.restore(preview, on: b) }
        check(try Data(contentsOf: file) == original && Data(contentsOf: other) == savedB)
        print("PASS read-only preview, single writer, invalid fixture, current revision and wrong page")
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        do {
            defer { try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
            await refuse { try await session.restore(preview, on: a) }
            check(try Data(contentsOf: file) == original)
            check(try await session.preview(page: a, revision: 0).current == preview.current)
        }
        print("PASS real write refusal preserves file and visible head")
        let restored = try await session.restore(preview, on: a)
        check(restored.ink == old && restored.revision == 3)
        let committed = try Data(contentsOf: file)
        let stale = try await session.preview(page: a, revision: 1)
        check(stale.source == preview.current)
        await refuse { try await session.restore(preview, on: a) }
        check(try Data(contentsOf: file) == committed && Data(contentsOf: other) == savedB)
        print("PASS retry appends exact bytes across revision gap, stale replay leaves both pages untouched")
        return (stale, restored)
    }
}
