import Foundation
#if SWIFT_PACKAGE
import FolioLibrary
import FolioStorage
#endif

public struct PageCreation: Codable, Equatable, Sendable {
    public let notebookID: UUID
    public let pageID: UUID
}

public enum PageCreationError: Error, Equatable {
    case busy, unsafePath, invalidNotebook, wrongOwner, staleCreation, archiveConflict
    case attachmentRequiresCreation
}

/// Own the LibraryStore exclusively so no caller can append between validation and publication.
public actor NotebookPages {
    private let library: LibraryStore
    private let root: URL
    private let receipt: URL
    private var creating = false
    private var active: Visit?
    private var requested: UUID?
    private var writers: [UUID: WeakStore] = [:]

    /// Check names only, before resuming the default notebook. A pending
    /// reservation or an unpublished archive still belongs to the catalog.
    func overlaps(_ candidates: Set<UUID>) async throws -> Bool {
        guard !candidates.isEmpty else { return false }
        let state = await library.snapshot()
        guard !creating else { throw PageCreationError.busy }
        if let pending = try lastCreation(), candidates.contains(pending.pageID) { return true }
        for item in state.items where item.kind == .notebook {
            guard candidates.isDisjoint(with: item.pageIDs) else { return true }
            let directory = try pageDirectory(item.id)
            guard try Self.check(directory, type: .typeDirectory) else { continue }
            for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                where file.pathExtension == "folio-page" {
                if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                   candidates.contains(id) { return true }
            }
        }
        return false
    }

    public init(appData: URL) throws {
        guard appData.isFileURL else { throw PageCreationError.unsafePath }
        root = appData.appendingPathComponent("folio-library", isDirectory: false)
        try Self.check(root, type: .typeDirectory)
        try Self.check(root.appendingPathComponent("folio-library.plist", isDirectory: false), type: .typeRegular)
        try Self.check(root.appendingPathComponent(".folio-library.lock", isDirectory: false), type: .typeRegular)
        receipt = root.appendingPathComponent("last-creation.plist")
        library = try LibraryStore(directory: root)
    }

    public func snapshot() async -> LibrarySnapshot { await library.snapshot() }

    public func place(_ request: LibraryPlacement, in path: [UUID],
                      expecting displayed: LibrarySnapshot) async throws -> LibraryOutcome {
        try await library.place(request, in: path, expecting: displayed)
    }

    @discardableResult
    public func apply(_ action: LibraryAction) async throws -> LibraryOutcome {
        if case .appendPage = action { throw PageCreationError.attachmentRequiresCreation }
        if case let .reorderPage(_, id, _) = action {
            guard !creating else { throw PageCreationError.busy }
            creating = true
            defer { creating = false }
            let result = try await library.apply(action)
            if active?.notebookID == id {
                active = nil
                requested = nil
            }
            return result
        }
        return try await library.apply(action)
    }

    /// A receipt survives acknowledgement loss. Membership in the catalog means committed.
    public func lastCreation() throws -> PageCreation? {
        guard try Self.check(receipt, type: .typeRegular) else { return nil }
        return try PropertyListDecoder().decode(PageCreation.self, from: Data(contentsOf: receipt))
    }

    /// Call only for a new user action. Resume a known attempt with finish instead.
    public func reserve(in notebookID: UUID) async throws -> PageCreation {
        guard !creating else { throw PageCreationError.busy }
        creating = true
        defer { creating = false }
        let state = await library.snapshot()
        guard state.items.contains(where: { $0.id == notebookID && $0.kind == .notebook }) else {
            throw PageCreationError.invalidNotebook
        }
        if let last = try lastCreation(), try !Self.attached(last, in: state) {
            guard last.notebookID == notebookID else { throw PageCreationError.busy }
            return last
        }
        return try await reserveNew(in: notebookID, state: state, writer: nil)
    }

    private func reserveNew(in notebookID: UUID, state: LibrarySnapshot, writer: PageStore?) async throws -> PageCreation {
        let ticket = PageCreation(notebookID: notebookID, pageID: UUID())
        guard try !Self.attached(ticket, in: state) else { throw PageCreationError.archiveConflict }
        let directory = try pageDirectory(notebookID)
        let store = try writer ?? PageStore(directory: directory)
        guard try await !store.pageIDs().contains(ticket.pageID) else { throw PageCreationError.archiveConflict }
        if writer != nil { try Task.checkCancellation() }
        try PropertyListEncoder().encode(ticket).write(to: receipt, options: .atomic)
        return ticket
    }

    /// The initial archive must be reproducible on retry. Never reconstruct a committed page.
    public func finish(_ ticket: PageCreation, initialArchive: Data) async throws -> LibrarySnapshot {
        guard !creating else { throw PageCreationError.busy }
        creating = true
        defer { creating = false }
        let state = await library.snapshot()
        return try await finish(ticket, initialArchive: initialArchive, state: state, writer: nil)
    }

    private func finish(_ ticket: PageCreation, initialArchive: Data, state: LibrarySnapshot,
                        writer: PageStore?) async throws -> LibrarySnapshot {
        let published = try Self.attached(ticket, in: state)
        if !published {
            guard try lastCreation() == ticket else { throw PageCreationError.staleCreation }
        }
        let directory = try pageDirectory(ticket.notebookID)
        let file = directory.appendingPathComponent(ticket.pageID.uuidString + ".folio-page")
        let store = try writer ?? PageStore(directory: directory)
        let exists = try Self.check(file, type: .typeRegular)
        if published {
            _ = try await store.load(ticket.pageID)
            return state
        }
        let page: StoredPage
        if exists {
            page = try await store.load(ticket.pageID)
        } else {
            page = try await store.createIfMissing(id: ticket.pageID, ink: initialArchive)
        }
        guard page.revision == 0, page.ink == initialArchive else { throw PageCreationError.archiveConflict }
        // Keep the page writer lock until the catalog write has completed, including on error.
        defer { withExtendedLifetime(store) {} }
        return try await library.apply(.appendPage(ticket.pageID, notebookID: ticket.notebookID)).snapshot
    }

    private static func attached(_ ticket: PageCreation, in state: LibrarySnapshot) throws -> Bool {
        guard state.items.contains(where: { $0.id == ticket.notebookID && $0.kind == .notebook }) else {
            throw PageCreationError.invalidNotebook
        }
        guard let owner = state.items.first(where: { $0.pageIDs.contains(ticket.pageID) }) else { return false }
        guard owner.id == ticket.notebookID else { throw PageCreationError.wrongOwner }
        return true
    }

    private func pageDirectory(_ id: UUID) throws -> URL {
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: false)
        try Self.check(root, type: .typeDirectory)
        try Self.check(directory, type: .typeDirectory)
        try Self.check(directory.appendingPathComponent(".writer", isDirectory: false), type: .typeRegular)
        return directory
    }

    /// Do not follow aliases into the default notebook or another notebook's directory.
    @discardableResult
    static func check(_ url: URL, type: FileAttributeType) throws -> Bool {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == type else { throw PageCreationError.unsafePath }
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return false
        }
    }
}

/// The writer wraps its original edit at capture, before crossing any asynchronous boundary.
public protocol CatalogSwipeEdit: Equatable, Sendable {
    var notebookID: UUID { get }
    var pageID: UUID { get }
    var session: UUID { get }
}

extension NotebookPages {
    /// The catalog supplies the store to the ink owner. Callers cannot substitute a different directory.
    public final class Visit: Sendable {
        public let id = UUID()
        public let notebookID, pageID: UUID
        public let order: [UUID]
        public let store: PageStore

        fileprivate init(_ book: UUID, _ page: UUID, _ order: [UUID], _ store: PageStore) {
            notebookID = book
            pageID = page
            self.order = order
            self.store = store
        }
    }

    private final class WeakStore {
        weak var value: PageStore?
        init(_ store: PageStore) { value = store }
    }

    /// Bind an existing published selection only. The first-page offer is a different operation.
    public func openVisit(in notebookID: UUID, pageID: UUID, order: [UUID]) async throws -> Visit {
        guard !creating, active == nil else { throw PageCreationError.busy }
        creating = true
        defer { creating = false }
        let state = await library.snapshot()
        guard order.contains(pageID), state.items.contains(where: {
            $0.id == notebookID && $0.kind == .notebook && $0.pageIDs == order
        }) else { throw PageCreationError.staleCreation }
        let directory = try pageDirectory(notebookID)
        let file = directory.appendingPathComponent(pageID.uuidString + ".folio-page")
        guard try Self.check(file, type: .typeRegular) else { throw PageCreationError.invalidNotebook }
        writers = writers.filter { $0.value.value != nil }
        let store = try writers[notebookID]?.value ?? PageStore(directory: directory)
        _ = try await store.load(pageID)
        try Task.checkCancellation()
        writers[notebookID] = WeakStore(store)
        let visit = Visit(notebookID, pageID, order, store)
        active = visit
        return visit
    }

    public func detach(_ visit: Visit) throws {
        guard active === visit else { return }
        guard !creating else { throw PageCreationError.busy }
        active = nil
        requested = nil
    }

    public struct BlankRequest<Edit: CatalogSwipeEdit>: Sendable {
        fileprivate let id = UUID()
        fileprivate let visit: Visit
        fileprivate let edit: Edit?
        fileprivate let revision: UInt64
        fileprivate let needsSave: Bool
    }

    /// One in-memory request per admitted final swipe. No reservation or file write yet.
    public func requestBlank<Edit: CatalogSwipeEdit>(in visit: Visit, after source: UUID, edit: Edit?,
                                                     revision: UInt64, needsSave: Bool) throws -> BlankRequest<Edit> {
        guard !creating, requested == nil else { throw PageCreationError.busy }
        guard active === visit, visit.pageID == source, visit.order.last == source,
              !needsSave || edit != nil else { throw PageCreationError.staleCreation }
        if let edit {
            guard edit.notebookID == visit.notebookID, edit.pageID == source,
                  edit.session == visit.id else { throw PageCreationError.staleCreation }
        }
        try Task.checkCancellation()
        let request = BlankRequest(visit: visit, edit: edit, revision: revision, needsSave: needsSave)
        requested = request.id
        return request
    }

    /// This is an in-memory acknowledgment. A first-page offer or a disk receipt cannot stand in for it.
    public struct PublishedBlank: Sendable {
        public let visitID: UUID
        public let ticket: PageCreation
        public let order: [UUID]
    }

    /// The caller keeps ink and navigation fenced until this returns. A nil revision consumes a refusal.
    public func publishBlank<Edit>(_ request: BlankRequest<Edit>, in visit: Visit,
                                   savedEdit: Edit?, savedRevision: UInt64?) async throws -> PublishedBlank {
        guard requested == request.id else { throw PageCreationError.staleCreation }
        requested = nil
        guard active === visit, request.visit === visit, request.edit == savedEdit, let savedRevision,
              request.needsSave ? savedRevision > request.revision : savedRevision == request.revision
        else { throw PageCreationError.staleCreation }
        return try await append(in: visit, revision: savedRevision, recovery: nil)
    }

    /// Explicit recovery of a known, unpublished append only. Published IDs come from the catalog.
    public func recoverBlank(_ ticket: PageCreation, in visit: Visit, following priorOrder: [UUID],
                             savedRevision: UInt64) async throws -> PublishedBlank {
        guard active === visit, requested == nil, visit.order == priorOrder, visit.pageID == visit.order.last,
              ticket.notebookID == visit.notebookID, !visit.order.contains(ticket.pageID)
        else { throw PageCreationError.staleCreation }
        return try await append(in: visit, revision: savedRevision, recovery: ticket)
    }

    private func append(in visit: Visit, revision: UInt64, recovery: PageCreation?) async throws -> PublishedBlank {
        guard !creating else { throw PageCreationError.busy }
        creating = true
        defer { creating = false }
        let state = await library.snapshot()
        let directory = try pageDirectory(visit.notebookID)
        let file = directory.appendingPathComponent(visit.pageID.uuidString + ".folio-page")
        guard state.items.first(where: { $0.id == visit.notebookID })?.pageIDs == visit.order,
              try Self.check(file, type: .typeRegular), try await visit.store.load(visit.pageID).revision == revision
        else { throw PageCreationError.staleCreation }
        try Task.checkCancellation()
        let last = try lastCreation()
        let ticket: PageCreation
        if let recovery {
            guard last == recovery, try !Self.attached(recovery, in: state) else { throw PageCreationError.staleCreation }
            ticket = recovery
        } else {
            if let last, try !Self.attached(last, in: state) { throw PageCreationError.busy }
            ticket = try await reserveNew(in: visit.notebookID, state: state, writer: visit.store)
        }
        let result = try await finish(ticket, initialArchive: Data(), state: state, writer: visit.store)
        guard result.items.first(where: { $0.id == visit.notebookID })?.pageIDs == visit.order + [ticket.pageID]
        else { throw PageCreationError.staleCreation }
        active = nil
        return PublishedBlank(visitID: visit.id, ticket: ticket, order: visit.order + [ticket.pageID])
    }
}

#if !SWIFT_PACKAGE
// A Library offer is scoped to the current inventory and last reservation.
// It never gives a swipe permission to append, or determines a saved position.
extension NotebookPages {
    struct FirstPage: Equatable, Sendable {
        let notebookID: UUID
        let pageID: UUID?
        let prior: PageCreation?
    }

    func firstPage(eligible: Set<UUID>, expecting items: [LibraryItem]) async throws -> FirstPage? {
        guard !eligible.isEmpty, !creating, active == nil, requested == nil else { return nil }
        creating = true
        defer { creating = false }
        let state = await library.snapshot()
        guard state.items == items else { return nil }
        let last = try lastCreation()
        let available = items.filter { $0.kind == .notebook && eligible.contains($0.id) }
        let target: LibraryItem
        if let last, try !Self.attached(last, in: state) {
            // A different pending creation blocks any fresh reservation.
            guard let row = available.first(where: { $0.id == last.notebookID && $0.pageIDs.isEmpty })
            else { return nil }
            target = row
        } else if let last, let row = available.first(where: {
            $0.id == last.notebookID && $0.pageIDs == [last.pageID]
        }) {
            target = row
        } else {
            let empty = available.filter { $0.pageIDs.isEmpty }
            guard empty.count == 1 else { return nil }
            target = empty[0]
        }

        // An unlisted archive is never a new book. Recovery can only load the
        // precise published file or finish the same uncommitted empty archive.
        let id = target.id
        let known = last?.notebookID == id ? last?.pageID : nil
        let directory = try pageDirectory(id)
        let exists = try Self.check(directory, type: .typeDirectory)
        let pages = exists ? try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "folio-page" } : []
        if !pages.isEmpty {
            guard let known, pages.count == 1, pages[0].lastPathComponent == known.uuidString + ".folio-page",
                  try Self.check(pages[0], type: .typeRegular),
                  try Self.check(directory.appendingPathComponent(".writer"), type: .typeRegular) else { return nil }
            let store = try writers[id]?.value ?? PageStore(directory: directory)
            let page = try await store.load(known)
            guard !target.pageIDs.isEmpty || (page.revision == 0 && page.ink.isEmpty) else { return nil }
        } else if !target.pageIDs.isEmpty { return nil }
        guard try lastCreation() == last, await library.snapshot() == state else { return nil }
        return FirstPage(notebookID: id, pageID: target.pageIDs.first, prior: last)
    }
}

// Exact stages the authored sources in one module. Keep the existing sibling
// alias check at activation, then let openVisit supply the only writer.
extension NotebookPages {
    func openWritingVisit(in notebook: UUID, page: UUID, order: [UUID]) async throws -> Visit {
        let directory = try pageDirectory(notebook)
        for other in order where other != page {
            try Self.check(directory.appendingPathComponent(other.uuidString + ".folio-page"), type: .typeRegular)
        }
        return try await openVisit(in: notebook, pageID: page, order: order)
    }

    // Only the ticketed organizer Add may append from a non-final page. It
    // cannot consume a swipe request or recover an unpublished reservation.
    func addFromOrganizer(in visit: Visit, savedRevision: UInt64) async throws -> PublishedBlank {
        guard active === visit, requested == nil else { throw PageCreationError.staleCreation }
        return try await append(in: visit, revision: savedRevision, recovery: nil)
    }
}
#endif
