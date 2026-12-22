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

/// Optional Library owner. It reopens the exact advertised position before
/// committing a switch. The original blank writer still owns its own index.
@MainActor
protocol NotebookCatalog: AnyObject {
    var current: OriginalPageTurns { get }
    var fixedPages: Bool { get }
    var needsLibrary: Bool { get }
    func shelf(visit: UUID) -> SavedShelf
    func open(book: UUID, page: UUID, admitted: @MainActor () -> Bool) async throws
    func addPDF(from file: URL, admitted: @MainActor () -> Bool) async throws
    func turn(_ request: NotebookRoutes.Request, admitted: @MainActor () -> Bool)
        async throws -> NotebookRoutes.Acknowledgment
}

/// One route queue for pages, Library and Continue. The Files picker owns
/// one admission from a settled Library visit, never the writer's canvas.
@MainActor
final class WriterNavigation: NotebookRouteOwner {
    private let original: OriginalPageTurns
    private let catalog: (any NotebookCatalog)?
    private var current: OriginalPageTurns { catalog?.current ?? original }
    private var picking = false
    private let decode: @MainActor (Data) throws -> Void
    private let settled: @MainActor () -> Bool
    private var library: (shelf: SavedShelf, source: NotebookRoutes.Page)?
    private(set) lazy var routes = NotebookRoutes(owner: self)

    static func originalID(_ writer: InkNotebook) throws -> UUID {
        // This writer is append-only. Namespace its first durable page UUID
        // as a book key (v4 -> custom v8), stable across sessions, with no
        // change to the notebook index. Never infer a key from a title.
        guard var key = writer.firstPageID?.uuid else { throw CocoaError(.fileReadCorruptFile) }
        key.6 ^= 0xc0
        return UUID(uuid: key)
    }

    init(writer: InkNotebook, catalog: (any NotebookCatalog)? = nil,
         settled: @escaping @MainActor () -> Bool,
         decode: @escaping @MainActor (Data) throws -> Void) throws {
        original = OriginalPageTurns(originalID: try Self.originalID(writer), writer: writer)
        self.catalog = catalog
        self.decode = decode
        self.settled = settled
        guard let page = original.savedPage, page.valid, current.savedPage?.valid == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let catalog, catalog.needsLibrary {
            library = (catalog.shelf(visit: UUID()), page)
        }
    }

    var inLibrary: Bool { library != nil }
    var book: UUID { current.originalID }
    var writer: InkNotebook { current.writer }

    var committedLocation: NotebookRoutes.Location? {
        guard settled(), let page = current.savedPage, page.valid else { return nil }
        if let library {
            return library.source == page ? .library(library.shelf) : nil
        }
        return .page(page)
    }

    func state(saving: Bool, mounted: Bool, strokes: Int, swipe: Bool) -> [String: Any] {
        var state = writer.state(saving: saving, canvasMounted: mounted && !inLibrary,
                                 visibleStrokeCount: inLibrary ? 0 : strokes)
        state["inLibrary"] = inLibrary
        state["swipeAvailable"] = swipe && !inLibrary
        state["fixedPages"] = catalog?.fixedPages == true
        state["book"] = book.uuidString
        state["visit"] = (library?.shelf.visit ?? writer.paperSession).uuidString
        state["revision"] = writer.active.flatMap { writer.pages.snapshot(for: $0) }.map { String($0.revision) } ?? ""
        state["shelf"] = library?.shelf.payload ?? ["visit": "", "items": [], "positions": [], "recent": NSNull()]
        if catalog?.needsLibrary == true {
            state["error"] = "The last PDF couldn’t be opened. Choose another notebook."
        }
        if routes.needsRecovery {
            state["ready"] = false
            state["error"] = "Page change could not be confirmed. Reopen Folio before continuing."
        }
        return state
    }

    /// Check both on admission and when the command reaches the writer queue.
    func accepts(_ command: WriterCommand) -> Bool {
        guard !picking, !routes.busy, !routes.needsRecovery else { return false }
        if let library {
            guard command.op == "openNotebook", command.visit == library.shelf.visit,
                  library.source == current.savedPage else { return false }
            return library.shelf.allows(folder: UUID(uuidString: command.folder), book: command.book, page: command.page)
        }
        guard command.op != "openNotebook", command.book == book,
              command.op != "newPage" || catalog?.fixedPages != true,
              command.visit == writer.paperSession,
              let source = writer.active, command.source == source,
              let live = writer.pages.snapshot(for: source), live.revision == command.revision else { return false }
        return command.op == "retry" || (writer.pages.pendingPageIDs.isEmpty && writer.contains(command.page))
    }

    enum ImportResult { case selected, cancelled, refused }

    func canImport(visit: UUID) -> Bool {
        !picking && catalog != nil && !routes.busy && !routes.needsRecovery &&
            library?.shelf.visit == visit && committedLocation != nil
    }

    func importPDF(visit: UUID, retainsOrigin: @MainActor () -> Bool = { true },
                   pick: @MainActor () async throws -> URL?) async -> ImportResult {
        guard let catalog, canImport(visit: visit), let held = library else { return .refused }
        picking = true
        defer { picking = false }
        routes.interrupt()
        func admitted() -> Bool {
            !Task.isCancelled && retainsOrigin() && !routes.busy && !routes.needsRecovery &&
                committedLocation == .library(held.shelf)
        }
        do {
            guard let file = try await pick() else { return .cancelled }
            guard admitted() else { return .refused }
            try await catalog.addPDF(from: file, admitted: admitted)
            library = nil
            return .selected
        } catch { return .refused }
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
        guard !picking, admitted() else { return .refused }
        switch request {
        case .returnToLibrary(let page):
            let shelf = catalog?.shelf(visit: UUID()) ?? SavedShelf(visit: UUID(), items: [
                .init(id: book, parentID: nil, title: "My notebook", kind: .notebook, pageIDs: page.order)
            ], positions: [.init(notebookID: book, pageID: page.pageID, reachable: true)], recent: book)
            guard shelf.isValid, admitted() else { return .refused }
            library = (shelf, page)
            return .selected
        case let .openNotebook(shelf, folder, target, page):
            guard let held = library, held.shelf == shelf, folder == nil,
                  shelf.allows(folder: folder, book: target, page: page) else { return .refused }
            if target != book || catalog?.needsLibrary == true {
                guard let catalog else { return .refused }
                do { try await catalog.open(book: target, page: page, admitted: admitted) }
                catch { return .refused }
                library = nil
                return .selected
            }
            guard held.source.pageID == page, writer.active == page,
                  let snapshot = writer.pages.snapshot(for: page), snapshot.revision == held.source.revision,
                  !snapshot.pending else { return .refused }
            do { try decode(snapshot.archive) } catch { return .refused }
            guard admitted() else { return .refused }
            writer.renewPaperSession()
            library = nil
            return .selected
        case .openPage, .append:
            if let catalog, catalog.fixedPages {
                return try await catalog.turn(request, admitted: admitted)
            }
            return try await original.apply(request, admitted: admitted, decode: decode)
        }
    }
}
