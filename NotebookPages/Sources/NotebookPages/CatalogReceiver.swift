import Foundation
#if canImport(FolioLibrary)
import FolioLibrary
import FolioStorage
#endif

/// Explicit catalog mode only. A failed open never selects a default notebook.
/// One actor owns both catalog membership and the current PageStore.
public actor CatalogReceiver {
    /// The host can lose its view or session across a disk read or decoding.
    public typealias Admission = @MainActor @Sendable () -> Bool

    public enum Refusal: Error { case invalid, stale, busy, pending, conflict }

    /// Issued only to the host. No JSON message can mint or confirm a surface.
    public struct Surface: Sendable {
        fileprivate let token = UUID()
        public let archive: Data
        public let revision: UInt64
    }

    private struct Position: Codable, Equatable {
        let book, page: UUID
    }

    private struct History: Codable, Equatable {
        var format = 1
        var recent: UUID?
        var positions: [Position] = []

        static func load(_ url: URL, catalog: LibrarySnapshot) throws -> Self {
            guard try NotebookPages.check(url, type: .typeRegular) else { return Self() }
            let history = try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url))
            var books = Set<UUID>()
            guard history.format == 1 else { throw Refusal.invalid }
            for position in history.positions {
                guard books.insert(position.book).inserted, catalog.items.contains(where: {
                    $0.id == position.book && $0.kind == .notebook && $0.pageIDs.contains(position.page)
                }) else { throw Refusal.invalid }
            }
            guard history.recent.map(books.contains) ?? books.isEmpty else { throw Refusal.invalid }
            return history
        }
    }

    private struct Active {
        let owner: Position
        let folder: String
        let store: PageStore
        var archive: Data
        var revision: UInt64
        var token: UUID?
        var visible: Int?
    }

    private struct Edit {
        let id = UUID()
        let archive: Data
        var save: PendingPageSave?
        var failed = false
    }

    private let pages: NotebookPages
    private let blank: Data
    private let validateArchive: @MainActor @Sendable (Data) throws -> Void
    private var catalog: LibrarySnapshot
    private var history: History
    private var first: (book: UUID, page: UUID?)?
    private var reservation: PageCreation?
    private var visit = UUID()
    private var active: Active?
    private var pending: Edit?
    private var busy = false
    private var highest = 0
    private var admitted: Int?
    private var completed: Int?

    /// The host supplies its own reproducible blank archive, including on recovery.
    public init(appData: URL, blank: Data,
                validateArchive: @escaping @MainActor @Sendable (Data) throws -> Void) async throws {
        try await validateArchive(blank)
        let pages = try NotebookPages(appData: appData)
        let catalog = await pages.snapshot()
        let history = try History.load(pages.readingPositionsURL, catalog: catalog)
        self.pages = pages
        self.blank = blank
        self.validateArchive = validateArchive
        self.catalog = catalog
        self.history = history

        // Missing position alone never authorizes opening a page. An interrupted
        // first page requires the actual reservation or a unique empty notebook.
        if let ticket = try await pages.lastCreation() {
            guard let book = catalog.items.first(where: { $0.id == ticket.notebookID && $0.kind == .notebook }),
                  !catalog.items.contains(where: { $0.id != book.id && $0.pageIDs.contains(ticket.pageID) })
            else { throw Refusal.conflict }
            if !book.pageIDs.contains(ticket.pageID) {
                guard book.pageIDs.isEmpty else { throw Refusal.conflict }
                first = (book.id, nil)
                reservation = ticket
            } else if book.pageIDs == [ticket.pageID] && !history.positions.contains(where: { $0.book == book.id }) {
                first = (book.id, ticket.pageID)
            }
        }
        if first == nil {
            let empty = catalog.items.filter { $0.kind == .notebook && $0.pageIDs.isEmpty }
            if empty.count == 1 { first = (empty[0].id, nil) }
        }
    }

    private func matches(_ surface: Surface) -> Bool {
        active?.token == surface.token && active?.visible != nil
    }

    public func prepareSurface(notebook: String, page: String, visitID: String) throws -> Surface {
        guard !busy, let current = active, current.token == nil, current.owner.book.uuidString == notebook,
              current.owner.page.uuidString == page, visit.uuidString == visitID else { throw Refusal.stale }
        // A destroyed surface can leave an unacknowledged edit in this exact
        // visit. Keep the durable revision until the replacement retries it.
        let surface = Surface(archive: pending?.archive ?? current.archive, revision: current.revision)
        active?.token = surface.token
        admitted = nil
        return surface
    }

    public func attached(_ surface: Surface, visibleStrokeCount: Int) throws {
        guard !busy, active?.token == surface.token, active?.visible == nil, visibleStrokeCount >= 0
        else { throw Refusal.stale }
        active?.visible = visibleStrokeCount
        admitted = nil
    }

    public func detach(_ surface: Surface) throws {
        guard pending == nil else { throw Refusal.stale }
        try retireForReplacement(surface)
    }

    // Host lifecycle only. Drop the capability, never the active owner, edit,
    // save ticket or revision. A replacement must repeat prepare + attached.
    func retireForReplacement(_ surface: Surface) throws {
        guard !busy, active?.token == surface.token else { throw Refusal.stale }
        active?.token = nil
        active?.visible = nil
        admitted = nil
    }

    /// A host must retain and resubmit any capture refused during a transition.
    public func capture(_ archive: Data, on surface: Surface, visibleStrokeCount: Int) throws -> UUID {
        guard !busy, matches(surface), visibleStrokeCount >= 0 else { throw Refusal.stale }
        admitted = nil
        let edit = Edit(archive: archive)
        pending = edit
        active?.visible = visibleStrokeCount
        return edit.id
    }

    public func save(_ edit: UUID, on surface: Surface,
                     admittedBy owner: Admission = { true }) async throws -> UInt64 {
        guard !busy, matches(surface), pending?.id == edit else { throw Refusal.stale }
        busy = true
        defer { busy = false }
        admitted = nil
        return try await persist(admittedBy: owner)
    }

    private func persist(admittedBy owner: Admission) async throws -> UInt64 {
        guard let current = active, var edit = pending else { throw Refusal.stale }
        do {
            let id = current.owner.page
            try await validateArchive(edit.archive)
            _ = try await pages.existingDirectory(for: current.owner.book, page: id)
            let stored = try await current.store.load(id)
            guard stored.revision == current.revision && stored.ink == current.archive else { throw Refusal.conflict }
            if edit.save == nil { edit.save = try await current.store.prepare(page: id, ink: edit.archive) }
            guard let save = edit.save, await owner(), try await current.store.commit(save)
            else { throw Refusal.stale }
            active?.archive = edit.archive
            active?.revision = save.revision
            pending = nil
            return save.revision
        } catch {
            edit.failed = true
            pending = edit
            throw error
        }
    }

    private func activate(_ owner: Position, in folder: String, admittedBy valid: Admission) async throws {
        let directory = try await pages.existingDirectory(for: owner.book, page: owner.page)
        let store: PageStore
        if let current = active, current.owner.book == owner.book { store = current.store }
        else { store = try PageStore(directory: directory) }
        let record = try await store.load(owner.page)
        // A structurally valid page can still contain an unreadable drawing.
        // Do not advance the durable reading position until it decodes.
        try await validateArchive(record.ink)
        guard await valid() else { throw Refusal.stale }
        var next = history
        next.recent = owner.book
        next.positions.removeAll { $0.book == owner.book }
        next.positions.append(owner)
        if next != history {
            let url = pages.readingPositionsURL
            guard try History.load(url, catalog: catalog) == history else { throw Refusal.conflict }
            try PropertyListEncoder().encode(next).write(to: url, options: .atomic)
        }
        history = next
        active = Active(owner: owner, folder: folder, store: store, archive: record.ink, revision: record.revision)
        if first?.book == owner.book {
            first = nil
            reservation = nil
        }
    }

    private struct Intent: Decodable {
        let serial: Int
        let fromVisit, action, book, page, target, destination, folder, title, edit, revision: String
    }

    private var bookID: String { active?.owner.book.uuidString ?? "" }
    private var pageID: String { active?.owner.page.uuidString ?? "" }
    private var editID: String { pending?.id.uuidString ?? "" }
    private var revision: String { String(active?.revision ?? 0) }

    private func path(_ folder: String) throws -> [UUID] {
        var current = folder
        var result = [UUID]()
        while !current.isEmpty {
            guard let row = catalog.items.first(where: { $0.id.uuidString == current && $0.kind == .folder }),
                  !result.contains(row.id) else { throw Refusal.invalid }
            result.append(row.id)
            current = row.parentID?.uuidString ?? ""
        }
        return result.reversed()
    }

    private func perform(_ q: Intent, settled: Surface?, admittedBy owner: Admission) async throws {
        guard q.fromVisit == visit.uuidString, q.book == bookID, q.page == pageID,
              q.edit == editID, q.revision == revision,
              q.action == "createNotebook" || q.title.isEmpty else { throw Refusal.stale }
        if let current = active {
            guard current.folder == q.folder, let settled, matches(settled) else { throw Refusal.stale }
        }
        guard pending == nil || q.action == "retry" else { throw Refusal.pending }
        guard try History.load(pages.readingPositionsURL, catalog: catalog) == history else { throw Refusal.conflict }

        guard await owner() else { throw Refusal.stale }
        switch q.action {
        case "createNotebook":
            guard active == nil, first == nil, q.target.isEmpty, q.destination.isEmpty,
                  !q.title.isEmpty, q.title == q.title.trimmingCharacters(in: .whitespacesAndNewlines)
            else { throw Refusal.invalid }
            let added = try await pages.place(.create(.notebook, title: q.title),
                                              in: path(q.folder), expecting: catalog)
            catalog = added.snapshot
            first = (added.itemID, nil)
        case "openFirstPage":
            guard active == nil, let offer = first, q.target == offer.book.uuidString,
                  q.destination == (offer.page?.uuidString ?? ""),
                  let item = catalog.items.first(where: { $0.id == offer.book && $0.kind == .notebook }),
                  (item.parentID?.uuidString ?? "") == q.folder,
                  item.pageIDs == (offer.page.map { [$0] } ?? [])
            else { throw Refusal.invalid }
            if let page = offer.page {
                try await activate(Position(book: offer.book, page: page), in: q.folder, admittedBy: owner)
            } else {
                // A failed activation can leave a committed page behind. Keep its
                // reservation until the position is durable. Never reserve twice.
                if reservation == nil { reservation = try await pages.reserve(in: offer.book) }
                guard let ticket = reservation, ticket.notebookID == offer.book else { throw Refusal.conflict }
                let updated = try await pages.finish(ticket, initialArchive: blank)
                try await activate(Position(book: offer.book, page: ticket.pageID), in: q.folder, admittedBy: owner)
                catalog = updated
            }
        case "openNotebook":
            guard active == nil,
                  let item = catalog.items.first(where: { $0.id.uuidString == q.target && $0.kind == .notebook }),
                  (item.parentID?.uuidString ?? "") == q.folder || (q.folder.isEmpty && history.recent == item.id),
                  let position = history.positions.first(where: { $0.book == item.id && $0.page.uuidString == q.destination })
            else { throw Refusal.invalid }
            try await activate(position, in: q.folder, admittedBy: owner)
        case "openPage":
            guard let current = active, q.target == q.book,
                  let item = catalog.items.first(where: { $0.id == current.owner.book }),
                  let page = item.pageIDs.first(where: { $0.uuidString == q.destination })
            else { throw Refusal.invalid }
            try await activate(Position(book: current.owner.book, page: page), in: q.folder, admittedBy: owner)
        case "returnToLibrary":
            guard active != nil, q.target.isEmpty, q.destination.isEmpty else { throw Refusal.invalid }
            active = nil
        case "retry":
            guard active != nil, pending?.failed == true, q.target == q.book, q.destination == q.page
            else { throw Refusal.invalid }
            _ = try await persist(admittedBy: owner)
            return
        default: throw Refusal.invalid
        }
        visit = UUID()
    }

    private func state() -> [String: Any] {
        func nullable(_ id: UUID?) -> Any {
            if let id { return id.uuidString }
            return NSNull()
        }
        let rows: [[String: Any]] = catalog.items.map {
            ["id": $0.id.uuidString, "kind": $0.kind.rawValue, "parentID": nullable($0.parentID),
             "title": $0.title, "pageIDs": $0.pageIDs.map(\.uuidString)]
        }
        let positions: [[String: Any]] = history.positions.map {
            ["notebookID": $0.book.uuidString, "pageID": $0.page.uuidString, "reachable": true]
        }
        let offer: Any
        if let first {
            offer = ["notebookID": first.book.uuidString, "pageID": nullable(first.page)]
        } else { offer = NSNull() }
        let catalogState: [String: Any] = [
            "protocol": "folio-catalog/1", "visit": visit.uuidString, "book": bookID,
            "items": rows, "positions": positions, "recent": nullable(history.recent),
            "firstPage": offer, "canCreate": first == nil, "edit": editID, "revision": revision
        ]
        let pages = catalog.items.first { $0.id.uuidString == bookID }?.pageIDs ?? []
        let cards = pages.enumerated().map { ["id": $1.uuidString, "title": "Page \($0 + 1)"] }
        let tool: [String: Any] = ["color": "#23272c", "width": 3.35, "custom": [], "recents": []]
        return [
            "catalog": catalogState, "ready": active != nil, "active": pageID,
            "canvasMounted": active?.visible != nil, "visibleStrokeCount": active?.visible ?? 0,
            "pages": cards, "tool": tool, "dirty": pending != nil, "failed": pending?.failed ?? false,
            "canUndo": false, "canRedo": false, "error": ""
        ]
    }

    private struct Read: Decodable {
        let serial: Int
        let phase, visit: String
    }

    /// Host-only settlement is required again for each writer action. The caller
    /// must fence input through the result. No surface is inferred from JSON.
    public func receive(_ packet: Data, settled: Surface? = nil,
                        admittedBy owner: Admission = { true }) async throws -> Data {
        guard !busy else { throw Refusal.busy }
        busy = true
        defer { busy = false }
        guard let body = try JSONSerialization.jsonObject(with: packet) as? [String: Any],
              let op = body["op"] as? String else { throw Refusal.invalid }
        let keys = Set(body.keys)
        if op == "state" {
            guard active == nil, keys == ["op"] else { throw Refusal.invalid }
            return try JSONSerialization.data(withJSONObject: state())
        }
        guard body["protocol"] as? String == "folio-catalog/1" else { throw Refusal.invalid }
        let result: [String: Any]
        switch op {
        case "catalogState":
            guard keys == ["op", "protocol", "phase", "visit", "serial"] else { throw Refusal.invalid }
            let read = try JSONDecoder().decode(Read.self, from: packet)
            guard read.visit == visit.uuidString else { throw Refusal.stale }
            switch read.phase {
            case "before":
                guard read.serial > highest, read.serial <= 9_007_199_254_740_991 else { throw Refusal.stale }
                highest = read.serial
                admitted = read.serial
                completed = nil
            case "after":
                guard completed == read.serial else { throw Refusal.stale }
            case "current":
                guard read.serial == 0 else { throw Refusal.invalid }
            default: throw Refusal.invalid
            }
            result = ["phase": read.phase, "serial": read.serial, "state": state()]
        case "catalogAction":
            guard keys == ["op", "protocol", "fromVisit", "serial", "action", "book", "page", "target",
                           "destination", "folder", "title", "edit", "revision"] else { throw Refusal.invalid }
            let intent = try JSONDecoder().decode(Intent.self, from: packet)
            guard admitted == intent.serial else { throw Refusal.stale }
            admitted = nil
            try await perform(intent, settled: settled, admittedBy: owner)
            completed = intent.serial
            result = ["ok": true, "serial": intent.serial, "fromVisit": intent.fromVisit,
                      "toVisit": visit.uuidString, "action": intent.action, "book": bookID,
                      "page": pageID, "savedEdit": intent.edit, "revision": revision]
        default: throw Refusal.invalid
        }
        return try JSONSerialization.data(withJSONObject: result)
    }
}
