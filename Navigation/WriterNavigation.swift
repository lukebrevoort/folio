import Foundation

/// One command is scoped to the surface that displayed it. "page" is the
/// destination, not the source of a page-list tap.
struct WriterCommand {
    let op: String
    let book, visit, page: UUID
    let source: UUID?
    let revision: UInt64?
    let folder: String

    init?(_ packet: [String: Any]) {
        guard let op = packet["op"] as? String,
              let book = (packet["book"] as? String).flatMap(UUID.init(uuidString:)),
              let visit = (packet["visit"] as? String).flatMap(UUID.init(uuidString:)),
              let page = (packet["page"] as? String).flatMap(UUID.init(uuidString:)),
              let source = packet["source"] as? String,
              let version = packet["revision"] as? String,
              let folder = packet["folder"] as? String else { return nil }
        if op == "openNotebook" {
            guard source.isEmpty, version.isEmpty, folder.isEmpty || UUID(uuidString: folder) != nil else { return nil }
        } else {
            guard ["returnToLibrary", "openPage", "newPage", "saveTool", "undo", "redo", "retry", "lasso", "fingerInput"].contains(op),
                  let id = UUID(uuidString: source), folder.isEmpty, op == "openPage" || id == page,
                  let value = UInt64(version), String(value) == version else { return nil }
        }
        self.op = op
        self.book = book
        self.visit = visit
        self.page = page
        self.source = UUID(uuidString: source)
        self.revision = UInt64(version)
        self.folder = folder
    }
}

/// Navigation on the one original notebook. No catalog directory is opened
/// here and no second PageStore, save queue, or reading position is created.
@MainActor
final class WriterNavigation: NotebookRouteOwner {
    private let original: OriginalPageTurns
    private let decode: @MainActor (Data) throws -> Void
    private let settled: @MainActor () -> Bool
    private var library: (shelf: SavedShelf, source: NotebookRoutes.Page)?
    private(set) lazy var routes = NotebookRoutes(owner: self)

    init(writer: InkNotebook, settled: @escaping @MainActor () -> Bool,
         decode: @escaping @MainActor (Data) throws -> Void) throws {
        // This writer is append-only. Namespace its first durable page UUID
        // as a book key (v4 -> custom v8), stable across sessions, with no
        // change to the notebook index. Never infer a key from a title.
        guard var key = writer.firstPageID?.uuid else { throw CocoaError(.fileReadCorruptFile) }
        key.6 ^= 0xc0
        original = OriginalPageTurns(originalID: UUID(uuid: key), writer: writer)
        self.decode = decode
        self.settled = settled
        guard original.savedPage?.valid == true else { throw CocoaError(.fileReadCorruptFile) }
    }

    var inLibrary: Bool { library != nil }
    var book: UUID { original.originalID }

    var committedLocation: NotebookRoutes.Location? {
        guard settled(), let page = original.savedPage, page.valid else { return nil }
        if let library {
            return library.source == page ? .library(library.shelf) : nil
        }
        return .page(page)
    }

    func state(saving: Bool, mounted: Bool, strokes: Int, swipe: Bool) -> [String: Any] {
        let writer = original.writer
        var state = writer.state(saving: saving, canvasMounted: mounted && !inLibrary,
                                 visibleStrokeCount: inLibrary ? 0 : strokes)
        state["inLibrary"] = inLibrary
        state["swipeAvailable"] = swipe && !inLibrary
        state["book"] = book.uuidString
        state["visit"] = (library?.shelf.visit ?? writer.paperSession).uuidString
        state["revision"] = writer.active.flatMap { writer.pages.snapshot(for: $0) }.map { String($0.revision) } ?? ""
        state["shelf"] = library?.shelf.payload ?? ["visit": "", "items": [], "positions": [], "recent": NSNull()]
        if routes.needsRecovery {
            state["ready"] = false
            state["error"] = "Page change could not be confirmed. Reopen Folio before continuing."
        }
        return state
    }

    /// Check both on admission and when the command reaches the writer queue.
    func accepts(_ command: WriterCommand) -> Bool {
        let writer = original.writer
        guard !routes.busy, !routes.needsRecovery, command.book == book else { return false }
        if let library {
            guard command.op == "openNotebook", command.visit == library.shelf.visit,
                  library.source == original.savedPage else { return false }
            return library.shelf.allows(folder: UUID(uuidString: command.folder), book: book, page: command.page)
        }
        guard command.op != "openNotebook", command.visit == writer.paperSession,
              let source = writer.active, command.source == source,
              let live = writer.pages.snapshot(for: source), live.revision == command.revision else { return false }
        return command.op == "retry" || (writer.pages.pendingPageIDs.isEmpty && writer.contains(command.page))
    }

    func navigate(_ command: WriterCommand) async -> NotebookRoutes.Result {
        guard accepts(command) else { return .ignored }
        if command.op == "openNotebook" {
            return await routes.openNotebook(visit: command.visit.uuidString, folder: command.folder,
                                             book: command.book.uuidString, page: command.page.uuidString)
        }
        guard case let .page(page)? = committedLocation else { return .ignored }
        switch command.op {
        case "returnToLibrary": return await routes.returnToLibrary(from: page)
        case "openPage": return await routes.openPage(command.page, from: page)
        default: return .ignored
        }
    }

    func apply(_ request: NotebookRoutes.Request,
               admitted: @MainActor () -> Bool) async throws -> NotebookRoutes.Acknowledgment {
        guard admitted() else { return .refused }
        switch request {
        case .returnToLibrary(let page):
            let shelf = SavedShelf(visit: UUID(), items: [
                .init(id: book, parentID: nil, title: "My notebook", kind: .notebook, pageIDs: page.order)
            ], positions: [.init(notebookID: book, pageID: page.pageID, reachable: true)], recent: book)
            guard shelf.isValid, admitted() else { return .refused }
            library = (shelf, page)
            return .selected
        case let .openNotebook(shelf, folder, target, page):
            let writer = original.writer
            guard let held = library, held.shelf == shelf, folder == nil, target == book,
                  held.source.pageID == page, writer.active == page,
                  let snapshot = writer.pages.snapshot(for: page), snapshot.revision == held.source.revision,
                  !snapshot.pending else { return .refused }
            do { try decode(snapshot.archive) } catch { return .refused }
            guard admitted() else { return .refused }
            writer.renewPaperSession()
            library = nil
            return .selected
        case .openPage, .append:
            return try await original.apply(request, admitted: admitted, decode: decode)
        }
    }
}
