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
    static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let file = root.appendingPathComponent(a.uuidString + ".folio-page")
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
