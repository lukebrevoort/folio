import Foundation

@main
struct OrganizerCheck {
    enum Failure: Error { case invalidInk, indexWrite, expectedRefusal }

    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var failWrite = false
        var book: InkNotebook? = try InkNotebook(directory: root) { data, url in
            if failWrite { throw Failure.indexWrite }
            try data.write(to: url, options: .atomic)
        }
        try await book!.resume(blank: Data([1]))
        let a = book!.active!
        try await book!.create(blank: Data([2]))
        let b = book!.active!
        if CommandLine.arguments.count == 2 {
            let state = book!.state(saving: false, canvasMounted: true)
            try JSONSerialization.data(withJSONObject: state, options: [.sortedKeys])
                .write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
            return
        }
        let indexURL = root.appendingPathComponent("folio-notebook.plist")
        let original = try Data(contentsOf: indexURL)

        func request(_ notebook: InkNotebook, _ target: UUID) -> [String: Any] {
            let state = notebook.state(saving: false)
            return ["op": "openOrganizerPage", "source": state["active"]!, "page": target.uuidString,
                    "session": state["pageSession"]!, "revision": String(state["pageRevision"] as! Int)]
        }
        let fields = request(book!, a)
        let fromB = InkNotebook.OrganizerRequest(fields)!
        var malformed = fields
        malformed.removeValue(forKey: "source")
        precondition(InkNotebook.OrganizerRequest(malformed) == nil)
        for (key, value) in [("page", UUID().uuidString), ("session", UUID().uuidString), ("source", a.uuidString)] {
            var bad = fields
            bad[key] = value
            do {
                try await book!.openFromOrganizer(InkNotebook.OrganizerRequest(bad)!) { _ in fatalError("invalid request loaded ink") }
                throw Failure.expectedRefusal
            } catch InkNotebook.OrganizerRefusal.stale {}
        }
        do {
            try await book!.openFromOrganizer(fromB) { _ in throw Failure.invalidInk }
            throw Failure.expectedRefusal
        } catch Failure.invalidInk {}
        let initialSession = book!.paperSession
        let revision = fromB.revision
        failWrite = true
        do {
            try await book!.openFromOrganizer(fromB) { _ in }
            throw Failure.expectedRefusal
        } catch Failure.indexWrite {}
        failWrite = false
        let unchanged = try Data(contentsOf: indexURL)
        precondition(unchanged == original && book!.active == b)
        precondition(book!.paperSession == initialSession)
        precondition(InkNotebook.OrganizerRequest(request(book!, a))!.revision == revision)
        print("PASS invalid envelope, stale session/source, unknown target, decode and index failures")

        // The destination is cached. Its file must still belong to that page.
        let folder = root.appendingPathComponent("folio-pages")
        let target = folder.appendingPathComponent(a.uuidString + ".folio-page")
        let source = folder.appendingPathComponent(b.uuidString + ".folio-page")
        let good = try Data(contentsOf: target)
        let other = try Data(contentsOf: source)
        var record = try PropertyListSerialization.propertyList(from: good, format: nil) as! [String: Any]
        record["ink"] = Data([99])
        let changed = try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
        record["ink"] = Data([1])
        record["revision"] = 42
        let newer = try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
        for bad in [nil, other, Data([0]), changed, newer] as [Data?] {
            if let bad { try bad.write(to: target) } else { try FileManager.default.removeItem(at: target) }
            do {
                try await book!.openFromOrganizer(fromB) { _ in fatalError("accepted stale cache") }
                throw Failure.expectedRefusal
            } catch let failure as Failure { throw failure }
              catch {}
            let after = try Data(contentsOf: indexURL)
            let sourceAfter = try Data(contentsOf: source)
            precondition(after == original && book!.active == b && sourceAfter == other)
            precondition(book!.pages.snapshot(for: a)?.archive == Data([1]))
            precondition((try? Data(contentsOf: target)) == bad)
        }
        try good.write(to: target)
        print("PASS cached target missing, wrong owner, corrupt, ink mismatch and revision mismatch")

        // Inject an edit exactly between loading the target and committing it.
        do {
            try await book!.openFromOrganizer(fromB) { bytes in
                precondition(bytes == Data([1]))
                precondition(book!.pages.replace(Data([3]), on: b) != nil)
            }
            throw Failure.expectedRefusal
        } catch InkNotebookError.unsavedInk {}
        do {
            try await book!.openFromOrganizer(fromB) { _ in fatalError("pending ink reached target load") }
            throw Failure.expectedRefusal
        } catch InkNotebookError.unsavedInk {}
        precondition(book!.active == b)
        let saved = try await book!.pages.retry(b)
        precondition(saved)
        let beforeSwitch = try [source, target].map { try Data(contentsOf: $0) }
        precondition(book!.paperSession == initialSession)
        try await book!.openFromOrganizer(fromB) { _ in }
        let afterSwitch = try [source, target].map { try Data(contentsOf: $0) }
        let updated = try Data(contentsOf: indexURL)
        precondition(book!.active == a && updated != original && beforeSwitch == afterSwitch)
        let nextSession = book!.paperSession
        precondition(nextSession != initialSession)
        let back = InkNotebook.OrganizerRequest(request(book!, b))!
        precondition(back.revision == revision + 1 && back.session == fromB.session)
        try await book!.openFromOrganizer(back) { precondition($0 == Data([3])) }
        precondition(book!.active == b)
        precondition(book!.paperSession != nextSession && book!.paperSession != initialSession)
        precondition(InkNotebook.OrganizerRequest(request(book!, a))!.revision == revision + 2)
        print("PASS paper and Pages tokens stable on failure, retired on switch, changed index only")
        print("PASS late edit, pending refusal, retry, correct target and source bytes")

        do {
            try await book!.openFromOrganizer(fromB) { _ in }
            throw Failure.expectedRefusal
        } catch InkNotebook.OrganizerRefusal.stale {}
        let duringLoad = InkNotebook.OrganizerRequest(request(book!, a))!
        do {
            try await book!.openFromOrganizer(duringLoad) { _ in
                try book!.select(a)
                try book!.select(b)
            }
            throw Failure.expectedRefusal
        } catch InkNotebook.OrganizerRefusal.stale {}
        precondition(book!.active == b)
        print("PASS rejected revision changed during load even when source matches again")
        let same = InkNotebook.OrganizerRequest(request(book!, b))!
        let unchangedPaper = book!.paperSession
        try await book!.openFromOrganizer(same) { _ in }
        precondition(book!.paperSession == unchangedPaper)
        precondition(InkNotebook.OrganizerRequest(request(book!, b))!.revision == same.revision + 1)
        do {
            try await book!.openFromOrganizer(same) { _ in }
            throw Failure.expectedRefusal
        } catch InkNotebook.OrganizerRefusal.stale {}
        let beforeRestart = InkNotebook.OrganizerRequest(request(book!, a))!
        book = nil
        let reopened = try InkNotebook(directory: root)
        try await reopened.resume(blank: Data())
        precondition(reopened.active == b)
        let cold = InkNotebook.OrganizerRequest(request(reopened, a))!
        do {
            try await reopened.openFromOrganizer(cold) { _ in throw Failure.invalidInk }
            throw Failure.expectedRefusal
        } catch Failure.invalidInk {}
        precondition(reopened.pages.snapshot(for: a) == nil && reopened.active == b)
        var retired = request(reopened, a)
        retired["session"] = beforeRestart.session
        do {
            try await reopened.openFromOrganizer(InkNotebook.OrganizerRequest(retired)!) { _ in }
            throw Failure.expectedRefusal
        } catch InkNotebook.OrganizerRefusal.stale {}
        try await reopened.openFromOrganizer(cold) { precondition($0 == Data([1])) }
        precondition(reopened.active == a)
        print("PASS cold failed decode did not poison retry")
        print("PASS A-B-A, same-page replay, relaunch and retired session")
    }
}
