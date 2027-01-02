import Foundation

@main struct LinksCheck {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        if CommandLine.arguments.last == "cold" {
            let ids = try JSONDecoder().decode(
                [UUID].self, from: Data(contentsOf: root.appendingPathComponent("expected")))
            let cold = try InkNotebook(directory: root)
            try await cold.resume(blank: Data([3]))
            let first = try await cold.pages.open(ids[0])
            let second = try await cold.pages.open(ids[1])
            precondition(cold.active == ids[0] && first.archive == Data([1]) && second.archive == Data([2]))
            print("PASS separate process cold reopen and both ink archives")
            return
        }
        let writer = try InkNotebook(directory: root)
        try await writer.resume(blank: Data([1]))
        let first = writer.active!
        try await writer.create(blank: Data([2]))
        let second = writer.active!
        let nav = try WriterNavigation(writer: writer, settled: { true }, decode: { _ in })
        guard case .page(let origin)? = nav.committedLocation else { fatalError() }
        let parked = await nav.routes.returnToLibrary(from: origin)
        guard parked == .selected, case .library(let shelf)? = nav.committedLocation else { fatalError() }
        // Control: a non-parked target must never be presented as the shelf's position.
        precondition(!shelf.allows(folder: nil, book: origin.book, page: first))
        print("CONTROL Library only admits the parked page")
        let store = try BoardStore(root: root)
        let board = try await store.create(title: "Links")
        precondition(board.format == 1)
        var editor = BoardEditor(document: board)
        let box = CGRect(x: -230, y: -51, width: 155, height: 92)
        let link = BoardLink(book: origin.book, page: first, region: box)
        try editor.attach(link)
        editor.undo()
        precondition(editor.document.cards.isEmpty)
        editor.redo()
        let saved = try await store.save(editor.document, camera: BoardCamera())
        let reopened = try await BoardStore(root: root).load(board.id)
        precondition(reopened == saved && reopened.format == 2 && reopened.cards == [link])
        var removal = BoardEditor(document: reopened)
        try removal.detach(link.id)
        precondition(removal.document.cards.isEmpty)
        removal.undo()
        precondition(removal.document.cards == [link])
        let before = removal.document
        do {
            try removal.attach(BoardLink(book: origin.book, page: first, region: .zero))
            fatalError("empty frame")
        } catch {}
        precondition(removal.document == before)
        func catalog(_ kind: SavedShelf.Item.Kind, _ pages: [UUID]) -> BoardCatalog {
            let id = origin.book
            return BoardCatalog(
                SavedShelf(
                    visit: UUID(),
                    items: [.init(id: id, parentID: nil, title: "Renamed", kind: kind, pageIDs: pages)],
                    positions: kind == .notebook
                        ? [.init(notebookID: id, pageID: second, reachable: true)] : [], recent: nil))
        }
        precondition(catalog(.notebook, [second, first]).label(link) == "Renamed · 2")
        precondition(catalog(.trashedNotebook, []).label(link) == "Notebook in Trash")
        precondition(catalog(.notebook, [second]).label(link) == "Page missing")
        precondition(BoardCatalog().label(link) == "Notebook missing")
        let stale = await nav.follow(link, visit: UUID())
        let deleted = await nav.follow(
            BoardLink(book: origin.book, page: UUID(), region: box), visit: shelf.visit)
        precondition(!stale && !deleted && nav.inLibrary && writer.active == second)
        let ok = await nav.follow(link, visit: shelf.visit)
        guard ok, case .page(let destination)? = nav.committedLocation else { fatalError() }
        precondition(destination.pageID == first && destination.book == origin.book)
        let back = await nav.routes.returnToLibrary(from: destination)
        precondition(back == .selected && nav.inLibrary)
        let replay = await nav.follow(link, visit: shelf.visit)
        precondition(!replay && nav.inLibrary)
        try JSONEncoder().encode([first, second]).write(to: root.appendingPathComponent("expected"))
        print(
            "PASS frame geometry and undo, rename/reorder, trash/deletion, separate files, non-parked page, return, stale visit"
        )
    }
}
