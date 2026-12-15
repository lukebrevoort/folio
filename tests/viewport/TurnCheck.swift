import Foundation

@main
enum TurnCheck {
    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (a, b) = try await exercise(root)
        let reopened = try InkNotebook(directory: root)
        try await reopened.resume(blank: Data())
        let source = try await reopened.pages.open(a)
        let destination = try await reopened.pages.open(b)
        precondition(reopened.active == b && source.archive == Data([4]) && destination.archive == Data([2]))
        precondition(!source.pending && !destination.pending)
        print("PASS stale revision, late edit, failed replacement, retry, detach, single turn and independent reopen")
    }

    @MainActor
    static func exercise(_ root: URL) async throws -> (UUID, UUID) {
        let book = try InkNotebook(directory: root)
        try await book.resume(blank: Data([1]))
        let a = book.active!
        try await book.create(blank: Data([2]))
        let b = book.active!
        try book.select(a)
        let size = CGSize(width: 405, height: 1200)
        let viewport = PaperViewport(pageID: a, paper: CGSize(width: 1000, height: 1250), size: size)!
        let nav = InkNavigation(viewport: viewport, notebook: book)
        let start = CGPoint(x: 250, y: 600), end = CGPoint(x: 100, y: 600)
        func swipe() -> InkNavigation.Turn? {
            nav.begin(start, in: book)
            return nav.release(end, in: book)
        }
        func apply(_ turn: InkNavigation.Turn) async throws -> Bool {
            try await nav.select(turn, in: book, validate: { precondition($0 == Data([2])) }, stillCurrent: { true })
        }
        let writer = nav.writer
        for contact in [InkNavigation.Writer.Contact.pencil, .other, .finger] {
            precondition(writer.beginNavigation(session: nav.session, contact: contact) == nil)
        }
        precondition(writer.request("in", ticket: writer.ticket))
        let drag = writer.beginNavigation(session: nav.session, contact: .finger)!
        writer.sample(drag, scale: writer.viewport.frame.scale, offset: CGPoint(x: 30, y: 0))
        writer.endNavigation(drag, cancelled: false)
        precondition(writer.viewport.frame.offset.x == 30)
        precondition(writer.beginNavigation(session: nav.session, contact: .pencil) == nil)
        precondition(swipe() == nil)
        precondition(writer.request("out", ticket: writer.ticket))
        nav.begin(start, in: book)
        nav.cancelFinger()
        precondition(nav.release(end, in: book) == nil)
        let previous = swipe()!
        let edit = book.pages.replace(Data([3]), on: a)!
        let stored = try await book.pages.persist(edit)
        let stale = try await apply(previous)
        precondition(stored && !stale && book.active == a)

        let late = swipe()!
        let opened = try await nav.select(late, in: book, validate: { _ in
            // A final drawing callback arrives after the destination loaded.
            _ = book.pages.replace(Data([4]), on: a)
        }, stillCurrent: { true })
        precondition(!opened && book.active == a && swipe() == nil)

        let directory = root.appendingPathComponent("folio-pages")
        let held = root.appendingPathComponent("held")
        try FileManager.default.moveItem(at: directory, to: held)
        try Data().write(to: directory)
        do {
            _ = try await book.pages.retry(a)
            preconditionFailure("expected a failed replacement")
        } catch {
            precondition(book.pages.snapshot(for: a)?.pending == true && swipe() == nil)
        }
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: held, to: directory)
        let retry = try await book.pages.retry(a)
        let replay = try await apply(late)
        precondition(retry && !replay && book.active == a)
        let detached = swipe()!
        var attached = true
        let changed = try await nav.select(detached, in: book, validate: { _ in attached = false },
                                           stillCurrent: { attached })
        let duplicate = try await apply(detached)
        precondition(!changed && !duplicate && book.active == a)
        let next = swipe()!
        let accepted = try await apply(next)
        let repeated = try await apply(next)
        precondition(accepted && !repeated && book.active == b)
        return (a, b)
    }
}
