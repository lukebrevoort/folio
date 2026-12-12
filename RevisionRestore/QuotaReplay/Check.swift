import Foundation

private enum Fixture: StrokeArchive {
    static func read(_ bytes: Data) throws -> [Int] { try JSONDecoder().decode([Int].self, from: bytes) }
    static func write(_ strokes: [Int]) throws -> Data { try JSONEncoder().encode(strokes) }
    static func bounds(_ stroke: Int) -> CGRect { .zero }
    static func translate(_ stroke: Int, by delta: CGSize) -> Int { stroke }
}

private typealias Replay = History<Fixture>
private func check(_ value: Bool) { precondition(value) }
private func ink(_ n: Int) -> Data { Data("[\(n)]".utf8) }
private let latest = Data(" [33,34,35]".utf8)

@main @MainActor
private struct Check {
    static func seed(_ root: URL, first: Data) async throws -> (UUID, UUID) {
        let book = try InkNotebook(directory: root)
        try await book.resume(blank: first)
        let a = book.active!
        try await book.create(blank: ink(99))
        let b = book.active!
        try book.select(a)
        return (a, b)
    }

    static func stroke(_ replay: Replay, _ bytes: Data) async throws -> Replay.Capture {
        _ = try await replay.send(.begin, using: replay.frame.ticket)
        return try await replay.send(.finish(bytes), using: replay.frame.ticket)
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (a,b) = try await seed(root, first: ink(0))
        let pages = root.appendingPathComponent("folio-pages")
        let fileA = pages.appendingPathComponent(a.uuidString + ".folio-page")
        let fileB = pages.appendingPathComponent(b.uuidString + ".folio-page")
        let pristineB = try Data(contentsOf: fileB)
        let (saved, history, stale) = try await exercise(root, fileA, b)
        check(try Data(contentsOf: fileB) == pristineB)
        let cold = try await Replay.resume(root, blank: ink(0))
        check(cold.frame.ticket.page == b && cold.frame.page.archive == ink(99))
        _ = try await cold.send(.open(a), using: cold.frame.ticket)
        let head = cold.frame.ticket
        check(head.page == a && head.revision == 34 && cold.frame.page.archive == latest)
        let records = try cold.records(a)
        check(records.count == 32)
        for i in 0..<32 {
            check(records[i] == Replay.Record(page: a, revision: UInt64(i), ink: ink(i)))
        }
        check(cold.requestRestore(records[0], using: stale) == .invalid)
        check(cold.requestRestore(records[0], using: head) == .full)
        check(cold.frame.ticket == head && cold.frame.page.archive == latest)
        check(try Data(contentsOf: fileA) == saved && Data(contentsOf: fileB) == pristineB)
        check(try Data(contentsOf: cold.file(a)) == history)
        print("PASS cold reopen B then A, exact completed ink, prior 32 records, old owner refused")
        print("PASS explicit restore refused with identical head, history and both page files")

        let other = root.appendingPathComponent("byte-cap")
        let padded = Data(repeating: 32, count: 1_048_576 - ink(0).count) + ink(0)
        let (id, _) = try await seed(other, first: padded)
        let bytes = try await Replay.resume(other, blank: ink(0))
        check(try await stroke(bytes, ink(1)) == .retained)
        let record = try bytes.records(id)[0]
        check(bytes.requestRestore(record, using: bytes.frame.ticket) == .full)
        check(try await stroke(bytes, latest) == .full)
        check(try bytes.records(id) == [record] && bytes.frame.page.archive == latest)
        print("PASS byte quota independent of current ink size")
    }

    static func exercise(_ root: URL, _ file: URL, _ b: UUID) async throws -> (Data, Data, Replay.Owner.Ticket) {
        let replay = try await Replay.resume(root, blank: ink(0))
        let a = replay.frame.ticket.page
        do {
            _ = try await Replay.resume(root, blank: ink(0))
            fatalError("second writer")
        } catch PageStoreError.alreadyOpen {}
        for i in 1...32 {
            check(try await stroke(replay, ink(i)) == .retained)
            if i == 1 {
                let record = try replay.records(a)[0]
                check(replay.requestRestore(record, using: replay.frame.ticket) == .requiresAtomicRestore)
            }
        }
        let before = try Data(contentsOf: file)
        let history = try Data(contentsOf: replay.file(a))
        check(try await stroke(replay, ink(32)) == .unchanged)
        check(try Data(contentsOf: file) == before)
        print("PASS sole writer, normal captures through 32 and unchanged ink deduplication")

        let fm = FileManager.default
        let dir = file.deletingLastPathComponent().path
        _ = try await replay.send(.begin, using: replay.frame.ticket)
        let pencil = replay.frame.ticket
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir)
        do {
            defer { try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir) }
            do {
                _ = try await replay.send(.finish(ink(33)), using: pencil)
                fatalError("unexpected write")
            } catch InkEditError.refused {}
            check(replay.frame.page.pending && replay.frame.page.archive == ink(33))
            do {
                _ = try await replay.send(.open(b), using: replay.frame.ticket)
                fatalError("pending switch")
            } catch InkEditError.refused {}
            check(try Data(contentsOf: file) == before && Data(contentsOf: replay.file(a)) == history)
        }
        check(try await replay.send(.retry, using: replay.frame.ticket) == .full)
        check(!replay.frame.page.pending && replay.frame.ticket.revision == 33)
        check(try await stroke(replay, latest) == .full)
        check(!replay.frame.page.pending && replay.frame.ticket.revision == 34)
        let saved = try Data(contentsOf: file)
        let stored = try PropertyListDecoder().decode(StoredPage.self, from: saved)
        check(stored.id == a && stored.revision == 34 && stored.ink == latest)
        print("PASS normal stroke at full count saves once through the primary writer")
        let old = replay.frame.ticket
        _ = try await replay.send(.open(b), using: old)
        let record = try replay.records(a)[0]
        check(replay.requestRestore(record, using: replay.frame.ticket) == .invalid)
        do {
            _ = try await replay.send(.finish(ink(77)), using: pencil)
            fatalError("late stroke")
        } catch InkEditError.stale {}
        check(try Data(contentsOf: replay.file(a)) == history && Data(contentsOf: file) == saved)
        print("PASS failed write preserves draft, switch refused, retry saved once, wrong page and stale callback refused")
        return (saved, history, old)
    }
}
