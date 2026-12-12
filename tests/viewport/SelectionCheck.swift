import Foundation

@main
enum SelectionCheck {
    enum Injected: Error { case index }

    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (a, b) = try await exercise(root)
        let reopened = try InkNotebook(directory: root)
        try await reopened.resume(blank: Data())
        let paper = PagePaper(notebook: reopened)
        precondition(reopened.active == a && paper.current() == "grid")
        let first = try await reopened.pages.open(a)
        let second = try await reopened.pages.open(b)
        try reopened.select(b)
        precondition(paper.current() == "ruled" && first.archive == Data([1]) && second.archive == Data([2]))
        print("PASS selection and paper generations, failed index, retry, stale menu and turn, exact bytes and reopen")
    }

    @MainActor
    static func exercise(_ root: URL) async throws -> (UUID, UUID) {
        var fail = false
        let book = try InkNotebook(directory: root) { data, url in
            if fail { throw Injected.index }
            try data.write(to: url, options: .atomic)
        }
        try await book.resume(blank: Data([1]))
        let paper = PagePaper(notebook: book)
        let a = book.active!
        let original = book.selectionGeneration
        try paper.select("grid", page: a, session: book.paperSession)
        precondition(book.selectionGeneration == original)
        try await book.create(blank: Data([2]))
        let b = book.active!
        try paper.select("ruled", page: b, session: book.paperSession)
        try book.select(a)

        func bytes() throws -> [Data] {
            try [a, b].flatMap { id in
                try ["folio-pages/\(id).folio-page", "\(id).folio-paper"].map {
                    try Data(contentsOf: root.appendingPathComponent($0))
                }
            }
        }
        let records = try bytes()
        let index = root.appendingPathComponent("folio-notebook.plist")
        let previous = try Data(contentsOf: index)
        let selection = book.selectionGeneration, session = book.paperSession
        try book.select(a)
        precondition(book.selectionGeneration == selection && book.paperSession == session && paper.current() == "grid")
        let nav = InkNavigation(viewport: PaperViewport(pageID: a, paper: CGSize(width: 1000, height: 1250),
                                                       size: CGSize(width: 405, height: 1200))!, notebook: book)
        func swipe() -> InkNavigation.Turn {
            nav.begin(CGPoint(x: 250, y: 600), in: book)
            return nav.release(CGPoint(x: 100, y: 600), in: book)!
        }
        func apply(_ turn: InkNavigation.Turn) async throws -> Bool {
            try await nav.select(turn, in: book, validate: { precondition($0 == Data([2])) }, stillCurrent: { true })
        }
        let failed = swipe()
        fail = true
        do {
            _ = try await apply(failed)
            preconditionFailure("expected index failure")
        } catch Injected.index {}
        fail = false
        let unchanged = try Data(contentsOf: index)
        let afterFailure = try bytes()
        precondition(previous == unchanged && afterFailure == records && book.active == a)
        precondition(book.selectionGeneration == selection && book.paperSession == session)
        let replay = try await apply(failed)
        precondition(!replay)
        let success = try await apply(swipe())
        precondition(success && book.active == b && paper.current() == "ruled")
        precondition(book.selectionGeneration != selection && book.paperSession != session)
        try book.select(a)
        let stale = swipe()
        try book.select(b)
        try book.select(a)
        let changed = try await apply(stale)
        precondition(!changed && book.active == a)
        do {
            try paper.select("blank", page: a, session: session)
            preconditionFailure("accepted old paper session")
        } catch PagePaper.Failure.stalePage {}
        let afterRetry = try bytes()
        precondition(records == afterRetry)
        return (a, b)
    }
}
