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
        failWrite = true
        do {
            try await book!.openFromOrganizer(fromB) { _ in }
            throw Failure.expectedRefusal
        } catch Failure.indexWrite {}
        failWrite = false
        let unchanged = try Data(contentsOf: indexURL)
        precondition(unchanged == original && book!.active == b)
        print("PASS invalid envelope, stale session/source, unknown target, decode and index failures")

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
        try await book!.openFromOrganizer(fromB) { _ in }
        precondition(book!.active == a)
        let back = InkNotebook.OrganizerRequest(request(book!, b))!
        try await book!.openFromOrganizer(back) { precondition($0 == Data([3])) }
        precondition(book!.active == b)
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
        try await book!.openFromOrganizer(same) { _ in }
        do {
            try await book!.openFromOrganizer(same) { _ in }
            throw Failure.expectedRefusal
        } catch InkNotebook.OrganizerRefusal.stale {}
        let beforeRestart = InkNotebook.OrganizerRequest(request(book!, a))!
        book = nil
        let reopened = try InkNotebook(directory: root)
        try await reopened.resume(blank: Data())
        precondition(reopened.active == b)
        var retired = request(reopened, a)
        retired["session"] = beforeRestart.session
        do {
            try await reopened.openFromOrganizer(InkNotebook.OrganizerRequest(retired)!) { _ in }
            throw Failure.expectedRefusal
        } catch InkNotebook.OrganizerRefusal.stale {}
        print("PASS A-B-A, same-page replay, relaunch and retired session")
    }
}
