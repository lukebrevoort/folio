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
            guard ["returnToLibrary", "openPage", "newPage", "saveTool", "undo", "redo", "retry", "lasso", "fingerInput", "paper", "exportPDF", "organizePages"].contains(op),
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
    var pageOrderNeedsRecovery: Bool { get }
    func shelf(visit: UUID) -> SavedShelf
    func open(book: UUID, page: UUID, admitted: @MainActor () -> Bool) async throws
    func addPDF(from file: URL, admitted: @MainActor () -> Bool) async throws
    func turn(_ request: NotebookRoutes.Request, admitted: @MainActor () -> Bool)
        async throws -> NotebookRoutes.Acknowledgment
}

extension NotebookCatalog {
    var pageOrderNeedsRecovery: Bool { false }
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
    private struct Library {
        let shelf: SavedShelf
        let source: NotebookRoutes.Page
        let filing: FilingVisit?
    }

    private let binding: FilingVisit.Binding?
    private var library: Library? {
        didSet { writerLabel = nil }
    }
    // Only Library can rename a notebook. Resolve the displayed name once
    // per opening, including cold resume, never on each stroke or page turn.
    private var writerLabel: (id: UUID, title: String)?

    private func bookTitle() -> String {
        guard !inLibrary else { return "" }
        if let writerLabel, writerLabel.id == book { return writerLabel.title }
        guard let page = current.savedPage else { return "" }
        let items = makeLibrary(from: page).shelf.items
        let title = items.first { $0.id == page.book && $0.kind == .notebook }?.title ?? ""
        writerLabel = (page.book, title)
        return title
    }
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
        if let books = catalog as? any FilingCatalog {
            guard books.ordinary.writer === writer else { throw CocoaError(.fileReadCorruptFile) }
            binding = FilingVisit.Binding(books)
        } else {
            binding = nil
        }
        self.decode = decode
        self.settled = settled
        guard let page = original.savedPage, page.valid, current.savedPage?.valid == true else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let catalog, catalog.needsLibrary {
            library = makeLibrary(from: page)
        }
    }

    private func makeLibrary(from source: NotebookRoutes.Page) -> Library {
        let visit = UUID()
        if catalog?.pageOrderNeedsRecovery != true, let binding, let filing = try? FilingVisit(binding, owner: self, source: source, visit: visit) {
            return Library(shelf: filing.shelf, source: source, filing: filing)
        }
        // A damaged layout must never be reset or used to authorize a folder.
        let raw = catalog?.shelf(visit: visit) ?? SavedShelf(visit: visit, items: [
            .init(id: book, parentID: nil, title: "My notebook", kind: .notebook, pageIDs: source.order)
        ], positions: [.init(notebookID: book, pageID: source.pageID, reachable: true)], recent: book)
        return Library(shelf: raw, source: source, filing: nil)
    }

    var filingVisit: UUID? { library?.filing?.shelf.visit }

    func canFile(visit: UUID) -> Bool {
        guard let held = library, let filing = held.filing, canImport(visit: visit),
              catalog?.needsLibrary == false else { return false }
        // The source must still be the raw catalog's confirmed Continue position.
        return filing.permitsOpen(visit: visit, folder: nil, book: held.source.book, page: held.source.pageID)
    }

    /// A blank writer needs asynchronous initialization. Fence other Library
    /// actions until its catalog entry and active writer are committed together.
    func applyFiling(_ request: FilingVisit.Request, admitted: @MainActor () -> Bool) async -> UUID? {
        guard case let .createNotebook(visit, input) = request else {
            return fileNotebook(request, admitted: admitted)
        }
        guard let books = catalog as? any FilingCatalog, let held = library,
              let filing = held.filing, canFile(visit: visit),
              let title = try? filing.blankTitle(input) else { return nil }
        picking = true
        defer { picking = false }
        func live() -> Bool {
            admitted() && !Task.isCancelled && !routes.busy && !routes.needsRecovery &&
                !books.needsLibrary && filing.permitsOpen(visit: visit, folder: nil,
                    book: held.source.book, page: held.source.pageID)
        }
        guard live() else { return nil }
        do {
            try await books.createBlank(title: title, admitted: live)
            library = nil
            return books.current.writer.paperSession
        } catch { return nil }
    }

    /// No suspension between publication of metadata and its replacement visit.
    func fileNotebook(_ request: FilingVisit.Request, admitted: @MainActor () -> Bool) -> UUID? {
        guard let held = library, let filing = held.filing, canFile(visit: request.visit) else { return nil }
        do {
            let next = try filing.filing(request, admitted: admitted)
            library = Library(shelf: next.shelf, source: held.source, filing: next)
            return next.shelf.visit
        } catch is NotebookOrganization.Failure {
            return nil
        } catch {
            // An atomic write can fail with an uncertain outcome. Re-read the
            // locked catalog on a fresh visit, never resubmit the operation.
            library = makeLibrary(from: held.source)
            return nil
        }
    }

    private func permitsOpen(_ held: Library, folder: UUID?, book: UUID, page: UUID) -> Bool {
        guard held.source == current.savedPage, committedLocation == .library(held.shelf),
              held.shelf.allows(folder: folder, book: book, page: page) else { return false }
        if let filing = held.filing {
            return filing.permitsOpen(visit: held.shelf.visit, folder: folder, book: book, page: page)
        }
        guard folder == nil else { return false }
        return catalog.map { $0.shelf(visit: held.shelf.visit) == held.shelf } ?? true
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
        state["bookTitle"] = bookTitle()
        state["visit"] = (library?.shelf.visit ?? writer.paperSession).uuidString
        state["revision"] = writer.active.flatMap { writer.pages.snapshot(for: $0) }.map { String($0.revision) } ?? ""
        state["shelf"] = library?.shelf.payload ?? ["visit": "", "items": [], "positions": [], "recent": NSNull(), "recoveryBook": NSNull()]
        if catalog?.needsLibrary == true {
            state["error"] = "The last notebook couldn’t be opened. Choose another notebook."
        }
        if let library, binding != nil, library.filing == nil {
            state["error"] = "Folder information couldn’t be read. Showing original notebook names. Editing is unavailable."
        }
        if routes.needsRecovery {
            state["ready"] = false
            state["error"] = "Page change could not be confirmed. Reopen Folio before continuing."
        }
        state["pageRecovery"] = catalog?.pageOrderNeedsRecovery == true
        if catalog?.pageOrderNeedsRecovery == true {
            state["ready"] = inLibrary
            state["error"] = "Page changes need recovery. Check available storage and reopen Folio. If this continues, keep the notebook files intact."
        }
        return state
    }

    /// Check both on admission and when the command reaches the writer queue.
    func accepts(_ command: WriterCommand, writableExportFrom origin: NotebookRoutes.Page? = nil) -> Bool {
        guard catalog?.pageOrderNeedsRecovery != true, !picking, !routes.busy, !routes.needsRecovery else { return false }
        if let library {
            guard command.op == "openNotebook", command.visit == library.shelf.visit,
                  library.source == current.savedPage else { return false }
            return permitsOpen(library, folder: UUID(uuidString: command.folder), book: command.book, page: command.page)
        }
        guard command.op != "openNotebook", command.book == book,
              (command.op != "newPage" && command.op != "paper" && command.op != "organizePages") || catalog?.fixedPages != true,
              command.op != "exportPDF" || catalog?.fixedPages == true ||
                  (catalog?.fixedPages == false && origin != nil && current.savedPage == origin),
              command.visit == writer.paperSession,
              let source = writer.active, command.source == source,
              let live = writer.pages.snapshot(for: source), live.revision == command.revision else { return false }
        return command.op == "retry" || (writer.pages.pendingPageIDs.isEmpty && writer.contains(command.page))
    }

    enum ImportResult { case selected, cancelled, refused }

    func canImport(visit: UUID) -> Bool {
        !picking && catalog != nil && catalog?.pageOrderNeedsRecovery != true && !routes.busy && !routes.needsRecovery &&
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
            let next = makeLibrary(from: page)
            guard next.shelf.isValid, admitted() else { return .refused }
            library = next
            return .selected
        case let .openNotebook(shelf, folder, target, page):
            guard let held = library, held.shelf == shelf else { return .refused }
            func stillAdmitted() -> Bool {
                admitted() && permitsOpen(held, folder: folder, book: target, page: page)
            }
            guard stillAdmitted() else { return .refused }
            if target != book || catalog?.needsLibrary == true {
                guard let catalog else { return .refused }
                do { try await catalog.open(book: target, page: page, admitted: stillAdmitted) }
                catch { return .refused }
                library = nil
                return .selected
            }
            guard held.source.pageID == page, writer.active == page,
                  let snapshot = writer.pages.snapshot(for: page), snapshot.revision == held.source.revision,
                  !snapshot.pending else { return .refused }
            do { try decode(snapshot.archive) } catch { return .refused }
            guard stillAdmitted() else { return .refused }
            writer.renewPaperSession()
            library = nil
            return .selected
        case .openPage, .append:
            // A trash batch can only be restored against its exact remaining order.
            if case .append = request, current.writer.deleted != nil { return .refused }
            if let catalog, catalog.fixedPages {
                return try await catalog.turn(request, admitted: admitted)
            }
            return try await current.apply(request, admitted: admitted, decode: decode)
        }
    }
}
