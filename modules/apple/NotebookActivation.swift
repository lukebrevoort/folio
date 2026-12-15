import Foundation

enum ActivationError: Error { case stale, unavailable, recovery }

@MainActor
protocol WritingBook: NavigationBook {
    var tool: PenSettings { get }
    func updateTool(_ tool: PenSettings) throws
    func addFromOrganizer(current: () -> Bool) async throws
}

extension InkNotebook: WritingBook {
    func addFromOrganizer(current: () -> Bool) async throws {
        guard current() else { throw ActivationError.stale }
        try await create(blank: Data(), current: current)
    }
}

/// Durable reading positions are separate from the catalog, never inferred from a title,
/// directory listing or the first page. Only the default book has a legacy index.
@MainActor
final class ReadingPositions {
    private struct Entry: Codable, Equatable {
        let notebook: UUID
        let page: UUID
        let tool: PenSettings
    }
    private struct History: Codable, Equatable {
        var legacy: UUID?
        var recent: UUID?
        var entries: [Entry] = []
    }
    private let url: URL
    private var history: History
    private var byID: [UUID: Entry] = [:]
    var recent: UUID? { history.recent }
    var legacy: UUID? { history.legacy }
    var visited: Set<UUID> { Set(byID.keys).union([recent].compactMap { $0 }) }
    func page(in id: UUID) -> UUID? { byID[id]?.page }
    func references(_ page: UUID) -> Bool { history.entries.contains { $0.page == page } }
    func tool(in id: UUID) -> PenSettings { byID[id]?.tool ?? .initial }

    init(appData: URL) throws {
        // The NotebookPages owner has already checked and locked the catalog root.
        url = appData.appendingPathComponent("folio-library/reading-positions.plist")
        if try NotebookPages.check(url, type: .typeRegular) {
            history = try PropertyListDecoder().decode(History.self, from: Data(contentsOf: url))
        } else { history = History() }
        // Decode rows before indexing. A dictionary decoder silently coalesces
        // duplicate saved positions, violating the Library's one-pair rule.
        var occupied = Set<UUID>()
        for entry in history.entries {
            guard byID[entry.notebook] == nil, occupied.insert(entry.page).inserted else {
                throw ActivationError.stale
            }
            byID[entry.notebook] = entry
        }
    }

    func record(_ id: UUID, page: UUID, tool: PenSettings, legacy: Bool = false) throws {
        var next = history
        if legacy {
            guard next.legacy == nil || next.legacy == id else { throw ActivationError.stale }
            next.legacy = id
        }
        guard !next.entries.contains(where: { $0.page == page && $0.notebook != id }) else {
            throw ActivationError.stale
        }
        let entry = Entry(notebook: id, page: page, tool: tool)
        if let index = next.entries.firstIndex(where: { $0.notebook == id }) { next.entries[index] = entry }
        else { next.entries.append(entry) }
        if !legacy || next.recent == nil { next.recent = id }
        if next != history {
            try PropertyListEncoder().encode(next).write(to: url, options: .atomic)
            history = next
            byID[id] = entry
        }
    }
}

struct WritingVisit: Equatable {
    let book: UUID
    let page: UUID
    let session: UUID

    var props: [String: String] {
        ["notebookId": book.uuidString, "pageId": page.uuidString, "visitId": session.uuidString]
    }

    func matches(_ props: [String: String]) -> Bool {
        self.props.allSatisfy { props[$0.key] == $0.value }
    }
}

/// The sole main-actor owner serializes activation with the existing writer queue.
/// Library has its own generation, so an old same-pair request cannot re-enter.
@MainActor
final class NotebookActivation {
    private let catalog: NotebookPages
    private let creation: CatalogCreation
    private let positions: ReadingPositions
    private var items: [LibraryItem]
    private var legacy: InkNotebook?
    private var libraryVisit = UUID()
    private var firstPage: NotebookPages.FirstPage?
    private(set) var book: (any WritingBook)?
    private var bookID: UUID?
    private(set) var needsRecovery = false
    private var unavailable = Set<UUID>()

    var visit: WritingVisit? {
        guard let book, let bookID, let page = book.active else { return nil }
        return WritingVisit(book: bookID, page: page, session: book.paperSession)
    }

    init(appData: URL, blank: Data, decode: (Data) throws -> Void) async throws {
        catalog = try NotebookPages(appData: appData)
        creation = CatalogCreation(pages: catalog)
        positions = try ReadingPositions(appData: appData)
        items = await catalog.snapshot().items
        let directory = appData.appendingPathComponent("folio-pages", isDirectory: true)
        let hasIndex = try NotebookPages.check(appData.appendingPathComponent("folio-notebook.plist"), type: .typeRegular)
        let hasPages = try NotebookPages.check(directory, type: .typeDirectory)
        if let legacyID = positions.legacy {
            guard hasPages, hasIndex, !items.contains(where: { $0.id == legacyID }) else {
                throw ActivationError.unavailable
            }
        }
        if hasIndex || hasPages {
            if hasPages { try NotebookPages.check(directory.appendingPathComponent(".writer"), type: .typeRegular) }
            // Hold both writer locks across inventory, validation and any legacy import.
            let original = try InkNotebook(directory: appData)
            var files = Set<UUID>()
            if hasPages {
                for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                    where file.pathExtension == "folio-page" {
                    try NotebookPages.check(file, type: .typeRegular)
                    guard let page = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                          files.insert(page).inserted else { throw ActivationError.stale }
                }
            }
            guard try await !catalog.overlaps(files.union(original.referencedPageIDs)) else {
                throw ActivationError.stale
            }
            try await original.resume(blank: blank)
            let id = positions.legacy ?? UUID()
            let published = Set(original.orderedIDs)
            guard published.count == original.orderedIDs.count,
                  !items.contains(where: { $0.id == id || !published.isDisjoint(with: $0.pageIDs) }),
                  let page = original.active, original.contains(page) else { throw ActivationError.stale }
            try decode(try await original.pages.open(page).archive)
            if positions.legacy == nil {
                try positions.record(id, page: page, tool: original.tool, legacy: true)
            }
            legacy = original
        }
        if let recent = positions.recent, let page = target(recent) {
            do { try await activate(recent, page: page, source: libraryVisit, current: { true }, decode: decode) }
            catch { unavailable.insert(recent) }
        }
        if book == nil { await refreshOffers() }
    }

    private struct Sheet {
        let kind: LibraryItem.Kind
        let snapshot: LibrarySnapshot
        let path: [String]
    }
    private var sheet: Sheet?
    private var path: [String] = []
    private var placementAllowed = false
    private var invitation: CatalogCreation.Offer?

    private func refreshOffers() async {
        firstPage = await verifiedFirstPage()
        placementAllowed = false
        // Never orphan a first page by creating two ambiguous empty books
        // or superseding an unclaimed or interrupted global receipt.
        guard firstPage == nil, !items.contains(where: { $0.kind == .notebook && $0.pageIDs.isEmpty }) else { return }
        do {
            if let last = try await catalog.lastCreation() {
                guard positions.page(in: last.notebookID) != nil,
                      items.contains(where: { $0.id == last.notebookID && $0.pageIDs.contains(last.pageID) }) else { return }
            }
            placementAllowed = true
        } catch { return }
    }

    /// The queue owns browsing and creation. A sheet is bound to one visit,
    /// snapshot and ordered folder path, never reconstructed from a title.
    func catalogCommand(_ request: [String: Any], current: () -> Bool) async throws -> [String: Any] {
        guard !Task.isCancelled, current(), book == nil, !needsRecovery,
              let verb = request["verb"] as? String, let kind = request["kind"] as? String,
              let destination = request["destination"] as? String, let title = request["title"] as? String,
              request["path"] as? [String] == path,
              let source = request["source"] as? [String: String], source == scope(grid: "")
        else { throw ActivationError.stale }
        var created = ""
        switch verb {
        case "browse":
            guard sheet == nil, kind.isEmpty, title.isEmpty else { throw ActivationError.stale }
            if !path.isEmpty, destination == (path.dropLast().last ?? "") {
                path.removeLast()
            } else {
                guard items.contains(where: {
                    $0.id.uuidString == destination && $0.kind == .folder && $0.parentID?.uuidString == path.last
                }) else { throw ActivationError.stale }
                path.append(destination)
            }
        case "begin":
            guard placementAllowed, sheet == nil, title.isEmpty, destination.isEmpty,
                  let itemKind = LibraryItem.Kind(rawValue: kind) else { throw ActivationError.stale }
            sheet = Sheet(kind: itemKind, snapshot: LibrarySnapshot(items: items), path: path)
        case "cancel":
            guard title.isEmpty, destination.isEmpty, sheet?.kind.rawValue == kind else { throw ActivationError.stale }
            sheet = nil
        case "submit":
            guard placementAllowed, destination.isEmpty, let draft = sheet, draft.kind.rawValue == kind,
                  draft.path == path, draft.snapshot.items == items else { throw ActivationError.stale }
            if path.isEmpty, legacy != nil, title.trimmingCharacters(in: .whitespacesAndNewlines) == "My notebook" {
                throw LibraryError.duplicateTitle
            }
            let result = try await creation.create(draft.kind, title: title, in: draft.path, expecting: draft.snapshot)
            // Even if the caller went away, refresh from the one committed
            // placement. A delayed callback cannot submit the same sheet again.
            sheet = nil
            items = result.placement.snapshot.items
            invitation = result.firstPage
            created = result.placement.itemID.uuidString
            await refreshOffers()
            guard !Task.isCancelled, current(), items.contains(where: {
                $0.id == result.placement.itemID && $0.parentID?.uuidString == path.last && $0.kind == draft.kind
            }), draft.kind == .folder ? invitation == nil :
                (firstPage?.notebookID == result.placement.itemID && invitation?.notebookID == firstPage?.notebookID)
            else {
                libraryVisit = UUID()
                throw ActivationError.stale
            }
        default: throw ActivationError.stale
        }
        libraryVisit = UUID()
        return ["path": path, "draft": sheet?.kind.rawValue ?? "", "created": created,
                "offered": created.isEmpty ? "" : invitation?.notebookID.uuidString ?? ""]
    }

    private func verifiedFirstPage() async -> NotebookPages.FirstPage? {
        let eligible = Set(items.compactMap { item -> UUID? in
            guard item.kind == .notebook, item.pageIDs.count <= 1, item.id != positions.recent,
                  item.id != positions.legacy, positions.page(in: item.id) == nil,
                  !unavailable.contains(item.id) else { return nil }
            return item.id
        })
        guard let offer = try? await catalog.firstPage(eligible: eligible, expecting: items) else { return nil }
        if let prior = offer.prior, prior.notebookID == offer.notebookID, positions.references(prior.pageID) {
            return nil
        }
        return offer
    }

    /// First open is a separate, single-use Library action. Never repair an
    /// absent saved position by opening an arbitrary published page.
    func openFirstPage(_ id: UUID, requested: String, source: UUID,
                       current: () -> Bool, decode: (Data) throws -> Void) async throws -> PageCreation {
        guard let offer = firstPage, offer.notebookID == id, requested == (offer.pageID?.uuidString ?? ""),
              items.contains(where: { $0.id == id && $0.parentID?.uuidString == path.last }),
              !needsRecovery, sheet == nil, book == nil, source == libraryVisit, current() else { throw ActivationError.stale }
        func admitted() -> Bool {
            !Task.isCancelled && current() && book == nil && libraryVisit == source && firstPage == offer
        }
        do {
            guard await verifiedFirstPage() == offer, admitted() else { throw ActivationError.stale }
            let token: CatalogCreation.Offer
            if let invitation { token = invitation }
            else {
                // Only an explicit tap on an independently verified cover
                // may resume an interrupted creation with no live token.
                token = try await creation.recover(id, expecting: LibrarySnapshot(items: items),
                                                   excluding: positions.visited)
            }
            guard admitted(), token.notebookID == id, token.pageID == offer.pageID else {
                throw ActivationError.stale
            }
            // Keep the cancellation boundary between reservation and writing
            // the archive. publish reuses this exact ticket, including retries.
            let ticket: PageCreation
            if let prior = offer.prior, prior.notebookID == id { ticket = prior }
            else {
                guard offer.pageID == nil, offer.prior.map({ positions.page(in: $0.notebookID) != nil }) ?? true
                else { throw ActivationError.stale }
                ticket = try await catalog.reserve(in: id)
            }
            guard admitted(), ticket.notebookID == id, !positions.references(ticket.pageID) else {
                throw ActivationError.stale
            }
            let result = try await creation.publish(token, notebookID: id, pageID: offer.pageID,
                                                    excluding: positions.visited)
            guard admitted(), result.notebookID == id, result.pageID == ticket.pageID,
                  result.snapshot.items.filter({ $0.id != id }) == items.filter({ $0.id != id }),
                  try await catalog.lastCreation() == ticket, admitted() else { throw ActivationError.stale }
            items = result.snapshot.items
            try await load(id, page: ticket.pageID, source: source, first: ticket, current: current, decode: decode)
            return ticket
        } catch {
            // Re-evaluate after a partial commit. A later tap receives a new
            // Library visit and can only finish or open the durable pair.
            if book == nil, source == libraryVisit {
                firstPage = nil
                libraryVisit = UUID()
                items = await catalog.snapshot().items
                if let invitation { await creation.dismiss(invitation) }
                invitation = nil
                await refreshOffers()
            }
            throw error
        }
    }

    private func target(_ id: UUID) -> UUID? {
        guard !unavailable.contains(id) else { return nil }
        if id == positions.legacy { return legacy?.active }
        guard let page = positions.page(in: id),
              items.contains(where: { $0.id == id && $0.kind == .notebook && $0.pageIDs.contains(page) }) else {
            return nil
        }
        return page
    }

    func activate(_ id: UUID, page: UUID, source: UUID,
                  current: () -> Bool, decode: (Data) throws -> Void) async throws {
        guard book == nil, sheet == nil, source == libraryVisit, current(), target(id) == page else {
            throw ActivationError.stale
        }
        try await load(id, page: page, source: source, first: nil, current: current, decode: decode)
    }

    private func load(_ id: UUID, page: UUID, source: UUID, first: PageCreation?,
                      current: () -> Bool, decode: (Data) throws -> Void) async throws {
        let next: any WritingBook
        if id == positions.legacy, let legacy { next = legacy }
        else {
            guard let item = items.first(where: { $0.id == id && $0.kind == .notebook }) else {
                throw ActivationError.stale
            }
            let visit = try await catalog.openWritingVisit(in: id, page: page, order: item.pageIDs)
            next = CatalogBook(visit, catalog: catalog, positions: positions)
        }
        do {
            guard current(), !Task.isCancelled else { throw ActivationError.stale }
            let snapshot = try await next.pages.open(page)
            try decode(snapshot.archive)
            let fresh = await catalog.snapshot().items
            if let first {
                guard first.notebookID == id, first.pageID == page, positions.page(in: id) == nil,
                      fresh.first(where: { $0.id == id })?.pageIDs == [page],
                      try await catalog.lastCreation() == first else { throw ActivationError.stale }
            } else if target(id) != page { throw ActivationError.stale }
            guard !Task.isCancelled, current(), book == nil, source == libraryVisit, fresh == items,
                  next.active == page, next.orderedIDs.contains(page),
                  !snapshot.pending else { throw ActivationError.stale }
            try positions.record(id, page: page, tool: next.tool)
            firstPage = nil
            (next as? InkNotebook)?.renewPaperSession()
            bookID = id
            book = next
            if let invitation { await creation.dismiss(invitation) }
            invitation = nil
            placementAllowed = false
        } catch {
            if let writer = next as? CatalogBook { try await writer.detach() }
            throw error
        }
    }

    func leave(visit source: WritingVisit, current: () -> Bool) async throws {
        guard let book, visit == source, book.pages.pendingPageIDs.isEmpty else { throw InkNotebookError.unsavedInk }
        let fresh = await catalog.snapshot().items
        guard !Task.isCancelled, current(), visit == source, book.pages.pendingPageIDs.isEmpty,
              source.book == positions.legacy ||
                fresh.first(where: { $0.id == source.book })?.pageIDs == book.orderedIDs else {
            throw ActivationError.stale
        }
        try positions.record(source.book, page: source.page, tool: book.tool)
        if let writer = book as? CatalogBook {
            try await writer.detach()
            guard !Task.isCancelled, current(), visit == source, book.pages.pendingPageIDs.isEmpty else {
                throw ActivationError.recovery
            }
        }
        items = fresh
        self.book = nil
        bookID = nil
        libraryVisit = UUID()
        unavailable.removeAll()
        await refreshOffers()
    }

    func requireRecovery() { needsRecovery = true }

    func scope(grid: String) -> [String: String] {
        guard let book, let visit, let page = book.pages.snapshot(for: visit.page) else {
            return ["book": "", "page": "", "visit": libraryVisit.uuidString, "revision": "", "edit": "", "grid": ""]
        }
        return ["book": visit.book.uuidString, "page": visit.page.uuidString, "visit": visit.session.uuidString,
                "revision": String(page.revision), "edit": book.pages.pendingEdit(on: visit.page)?.id.uuidString ?? "",
                "grid": grid]
    }

    func state(grid: String, revisions: [UUID: UInt64], saving: Bool,
               mounted: Bool, strokes: Int) -> [String: Any] {
        let snapshot = visit.flatMap { book?.pages.snapshot(for: $0.page) }
        let pending = book?.pages.pendingPageIDs.isEmpty == false
        var rows: [[String: Any]] = []
        var history: [[String: Any]] = []
        func add(_ id: UUID, _ title: String, _ kind: String, _ parent: UUID?, _ pages: [UUID]) {
            rows.append(["id": id.uuidString, "title": title, "kind": kind,
                         "parentID": parent?.uuidString as Any? ?? NSNull(), "pageIDs": pages.map(\.uuidString)])
            if let page = target(id) {
                history.append(["notebookID": id.uuidString, "pageID": page.uuidString, "reachable": true])
            }
        }
        if book == nil {
            if let id = positions.legacy, let legacy { add(id, "My notebook", "notebook", nil, legacy.orderedIDs) }
            for item in items { add(item.id, item.title, item.kind.rawValue, item.parentID, item.pageIDs) }
        }
        let pages = (book?.orderedIDs ?? []).enumerated().map { offset, id in
            ["id": id.uuidString, "title": "Page \(offset + 1)",
             "revision": (book?.pages.snapshot(for: id)?.revision ?? revisions[id]).map(String.init) ?? ""]
        }
        var first: Any = NSNull()
        if book == nil, !needsRecovery, let firstPage {
            first = ["notebookID": firstPage.notebookID.uuidString,
                     "pageID": firstPage.pageID?.uuidString as Any? ?? NSNull()] as [String: Any]
        }
        return [
            "ready": true, "canvasMounted": mounted, "visibleStrokeCount": strokes, "error": "",
            "folderPath": path, "folderID": path.last as Any? ?? NSNull(),
            "draftKind": sheet?.kind.rawValue ?? "", "canCreate": placementAllowed,
            "inLibrary": book == nil, "items": rows, "positions": history, "firstPage": first,
            "recentID": positions.recent?.uuidString as Any? ?? NSNull(),
            "scope": scope(grid: grid), "recovery": needsRecovery,
            "pages": pages, "active": visit?.page.uuidString ?? "",
            "tool": (book?.tool ?? .initial).reply, "dirty": pending, "failed": pending && !saving,
            "canUndo": snapshot?.canUndo ?? false, "canRedo": snapshot?.canRedo ?? false
        ]
    }
}
