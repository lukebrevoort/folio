import Foundation

/// The Exact module queues calls in arrival order, including across page switches.
@MainActor
final class InkPages {
    struct Snapshot {
        let archive: Data
        let revision: UInt64
        let pending: Bool
        let canUndo: Bool
        let canRedo: Bool
    }

    struct Edit: Equatable {
        let pageID: UUID
        fileprivate let id = UUID()
    }

    struct DrainResult {
        let expired: Bool
        let failedPageIDs: [UUID]
    }

    private struct Draft {
        let edit: Edit
        var save: PendingPageSave?
    }

    private struct Page {
        var archive: Data
        var revision: UInt64
        var pending: Draft?
        var undo: [Data] = []
        var redo: [Data] = []

        init(_ stored: StoredPage) {
            archive = stored.ink
            revision = stored.revision
        }

        var snapshot: Snapshot {
            Snapshot(archive: archive, revision: revision, pending: pending != nil, canUndo: !undo.isEmpty, canRedo: !redo.isEmpty)
        }

        mutating func stage(_ archive: Data, for pageID: UUID) -> Edit {
            let edit = Edit(pageID: pageID)
            self.archive = archive
            pending = Draft(edit: edit)
            return edit
        }
    }

    private let store: PageStore
    private var pages: [UUID: Page] = [:]

    init(directory: URL) throws {
        store = try PageStore(directory: directory)
    }

    func create(archive: Data) async throws -> UUID {
        let stored = try await store.create(ink: archive)
        pages[stored.id] = Page(stored)
        return stored.id
    }

    func prepareCreation(id: UUID, archive: Data) async throws {
        let stored = try await store.createIfMissing(id: id, ink: archive)
        if pages[id] == nil { pages[id] = Page(stored) }
    }

    var pendingPageIDs: [UUID] { pages.compactMap { $0.value.pending == nil ? nil : $0.key } }

    func list() async throws -> [UUID] {
        try await store.pageIDs().sorted { $0.uuidString < $1.uuidString }
    }

    func open(_ id: UUID) async throws -> Snapshot {
        if let page = pages[id] { return page.snapshot }
        let page = Page(try await store.load(id))
        pages[id] = page
        return page.snapshot
    }

    func snapshot(for id: UUID) -> Snapshot? { pages[id]?.snapshot }

    func replace(_ archive: Data, on id: UUID) -> Edit? {
        guard var page = pages[id], page.archive != archive else { return nil }
        if page.undo.count == 32 { page.undo.removeFirst() }
        page.undo.append(page.archive)
        page.redo.removeAll()
        let edit = page.stage(archive, for: id)
        pages[id] = page
        return edit
    }

    func undo(on id: UUID) -> Edit? {
        guard var page = pages[id], let previous = page.undo.popLast() else { return nil }
        page.redo.append(page.archive)
        let edit = page.stage(previous, for: id)
        pages[id] = page
        return edit
    }

    func redo(on id: UUID) -> Edit? {
        guard var page = pages[id], let next = page.redo.popLast() else { return nil }
        page.undo.append(page.archive)
        let edit = page.stage(next, for: id)
        pages[id] = page
        return edit
    }

    @discardableResult
    func persist(_ edit: Edit, whileAllowed: () -> Bool = { true }) async throws -> Bool {
        try Task.checkCancellation()
        guard whileAllowed() else { throw CancellationError() }
        let id = edit.pageID
        guard let page = pages[id], let pending = page.pending, pending.edit == edit else { return false }
        let save: PendingPageSave
        if let existing = pending.save {
            save = existing
        } else {
            save = try await store.prepare(page: id, ink: page.archive)
            guard var current = pages[id], current.pending?.edit == edit else { return false }
            current.pending?.save = save
            pages[id] = current
        }
        try Task.checkCancellation()
        guard whileAllowed() else { throw CancellationError() }
        guard try await store.commit(save), var current = pages[id] else { return false }
        current.revision = save.revision
        if current.pending?.edit == edit { current.pending = nil }
        pages[id] = current
        return true
    }

    /// One pass over the drafts present at entry. Call from the existing save
    /// queue. Expiration stops new writes, but an in-flight commit still owns its acknowledgement.
    func drainPending(whileAllowed: () -> Bool) async -> DrainResult {
        let edits = pendingPageIDs.sorted { $0.uuidString < $1.uuidString }
            .compactMap { pages[$0]?.pending?.edit }
        var failures: [UUID] = []
        for edit in edits {
            do {
                _ = try await persist(edit, whileAllowed: whileAllowed)
            } catch is CancellationError {
                return DrainResult(expired: true, failedPageIDs: failures)
            } catch {
                failures.append(edit.pageID)
            }
        }
        return DrainResult(expired: Task.isCancelled || !whileAllowed(), failedPageIDs: failures)
    }

    @discardableResult
    func retry(_ id: UUID) async throws -> Bool {
        guard let edit = pages[id]?.pending?.edit else { return false }
        return try await persist(edit)
    }
}
