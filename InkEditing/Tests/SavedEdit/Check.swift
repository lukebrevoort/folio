import Foundation

@main @MainActor
private enum SavedEditCheck {
    typealias Navigation = NotebookNavigation

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[2])
        let book = try InkNotebook(directory: root.appendingPathComponent("legacy"))
        try await book.resume(blank: Data())
        let expected = root.appendingPathComponent("order")
        if CommandLine.arguments[1] == "verify" {
            let ids = try JSONDecoder().decode([UUID].self, from: Data(contentsOf: expected))
            let source = try await book.pages.open(ids[0]), blank = try await book.pages.open(ids[1])
            let physical = try await book.pages.list()
            precondition(book.active == ids[1] && Set(physical) == Set(ids))
            precondition(source.archive == Data([11, 22, 55]) && source.revision == 3 && !source.pending)
            precondition(blank.archive.isEmpty && blank.revision == 0)
            print("PASS new process reopened the final stroke and exactly one selected blank")
            return
        }

        let page = book.active!, session = UUID(), size = CGSize(width: 800, height: 1000)
        let start = CGPoint(x: 400, y: 500), end = CGPoint(x: 320, y: 500)
        let first = Navigation.Edit(original: book.pages.replace(Data([11, 22]), on: page)!, session: session)
        var live = Navigation.Swipe.Context(session: session, pages: [page],
            viewport: PaperViewport(pageID: page, paper: size, size: size)!,
            ink: .needsCommit(first), pencilIdle: true, navigationIdle: true, horizontalPanRoom: 0)
        var redo: InkPages.Edit?
        let nav = Navigation(current: { (book, live) }, save: { request in
            guard try await book.pages.persist(request.original) else { return nil }
            if request == first {
                // Hold the genuine success until Undo and Redo have saved identical ink.
                let before = book.pages.snapshot(for: page)!
                _ = book.pages.undo(on: page)!
                let newer = book.pages.redo(on: page)!
                redo = newer
                let saved = try await book.pages.persist(newer)
                let after = book.pages.snapshot(for: page)!
                precondition(saved && newer != request.original && before.archive == after.archive)
                precondition(after.revision == 2 && !after.pending)
            }
            guard book.pages.savedRevision(for: request.original) != nil else { return nil }
            live.ink = .saved(request)
            return request
        }, decode: { _ in })!

        let stale = nav.begin(at: start, singleDirectFinger: true)!
        let refused = await nav.release(stale, at: end, singleDirectFinger: true)
        let existing = try await book.pages.list()
        if case .selected(let added) = refused {
            precondition(added != page && book.active == added && Set(existing) == [page, added])
            fatalError("obsolete same-page acknowledgment authorized an append")
        }
        precondition(refused == .refused(.save) && book.active == page && existing == [page])
        precondition(book.pages.savedRevision(for: redo!) == 2)
        print("PASS old success refused after byte-identical Redo, no blank created")

        // Separate stores can have the same page UUID, revision and archive.
        let other = try InkPages(directory: root.appendingPathComponent("other"))
        try await other.prepareCreation(id: page, archive: Data())
        for bytes in [Data([11]), Data([11, 22])] {
            let edit = other.replace(bytes, on: page)!
            let accepted = try await other.persist(redo!)
            let saved = try await other.persist(edit)
            precondition(!accepted && saved && book.pages.savedRevision(for: edit) == nil)
        }
        precondition(other.snapshot(for: page)?.revision == 2 && other.savedRevision(for: redo!) == nil)
        print("PASS matching page, revision and bytes in another writer did not transfer the receipt")

        let final = Navigation.Edit(original: book.pages.replace(Data([11, 22, 55]), on: page)!, session: session)
        precondition(book.pages.savedRevision(for: redo!) == nil && book.pages.savedRevision(for: final.original) == nil,
                     "pending final ink must invalidate earlier proof")
        live.ink = .needsCommit(final)
        let fresh = nav.begin(at: start, singleDirectFinger: true)!
        let reply = await nav.release(fresh, at: end, singleDirectFinger: true)
        let blank = book.active!
        precondition(reply == .selected(blank) && blank != page && book.pages.savedRevision(for: final.original) == 3)
        let repeated = await nav.release(stale, at: end, singleDirectFinger: true)
        precondition(repeated == .ignored)
        try JSONEncoder().encode([page, blank]).write(to: expected)
        print("PASS fresh swipe saved final ink at revision 3 before one append")
    }
}
