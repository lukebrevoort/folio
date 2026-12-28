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
        let latest: Edit?
    }

    struct Edit: Equatable {
        let pageID: UUID
        fileprivate let id = UUID()
    }

    // One canvas contact holds a copy-on-write history checkpoint. Keeping
    // both stacks also preserves the oldest entry at the 32-step limit.
    final class Erase {
        fileprivate let pageID: UUID
        let original: Data
        fileprivate let undo, redo: [Data]
        fileprivate let revision: UInt64?
        fileprivate var latest: Edit?
        fileprivate var receipt: EraseReceipt?

        fileprivate init(_ id: UUID, page: Page) {
            pageID = id
            original = page.archive
            undo = page.undo
            redo = page.redo
            revision = page.pending == nil ? page.revision : nil
            latest = page.latest
        }
    }

    fileprivate struct Draft {
        let edit: Edit
        var save: PendingPageSave?
        var erase: Erase?
    }

    fileprivate struct Page {
        var archive: Data
        var revision: UInt64
        var pending: Draft?
        var latest: Edit?
        var undo: [Data] = []
        var redo: [Data] = []

        init(_ stored: StoredPage) {
            archive = stored.ink
            revision = stored.revision
        }

        var snapshot: Snapshot {
            Snapshot(archive: archive, revision: revision, pending: pending != nil,
                     canUndo: !undo.isEmpty, canRedo: !redo.isEmpty, latest: latest)
        }

        mutating func stage(_ archive: Data, for pageID: UUID) -> Edit {
            let edit = Edit(pageID: pageID)
            self.archive = archive
            latest = edit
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

    func loadSaved(_ id: UUID) async throws -> StoredPage { try await store.load(id) }

    func open(_ id: UUID) async throws -> Snapshot {
        if let page = pages[id] { return page.snapshot }
        let page = Page(try await store.load(id))
        pages[id] = page
        return page.snapshot
    }

    func snapshot(for id: UUID) -> Snapshot? { pages[id]?.snapshot }

    func beginErase(on id: UUID) -> Erase? {
        pages[id].map { Erase(id, page: $0) }
    }

    func replace(_ archive: Data, on id: UUID, erase: Erase? = nil) -> Edit? {
        guard var page = pages[id], page.archive != archive else { return nil }
        if let erase {
            guard erase.pageID == id, erase.latest == page.latest else { return nil }
            // A post-lift correction belongs to this contact, not a second
            // edit. Rebuild from the same starting point on every sample.
            page.undo = erase.undo
            page.redo = erase.redo
        }
        let restoring = archive == erase?.original
        if !restoring {
            if page.undo.count == 32 { page.undo.removeFirst() }
            page.undo.append(erase?.original ?? page.archive)
            page.redo.removeAll()
        }
        let edit = page.stage(archive, for: id)
        erase?.latest = edit
        page.pending?.erase = erase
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
    func persist(_ edit: Edit) async throws -> Bool {
        let id = edit.pageID
        guard let page = pages[id], let pending = page.pending, pending.edit == edit else { return false }
        // The module serializes writes. Keep the receipt even if the
        // canvas restored the drawing while this write was suspended.
        // A dirty starting page needs an ordinary save of its unsaved ink.
        if let erase = pending.erase, let baseline = erase.revision {
            let revision: UInt64
            if page.archive == erase.original {
                if let receipt = erase.receipt {
                    revision = try await store.retractErase(receipt)
                    erase.receipt = nil
                } else {
                    revision = baseline
                }
            } else {
                let receipt = try await store.saveErase(page: id, ink: page.archive, replacing: erase.original,
                                                        revision: baseline, correcting: erase.receipt)
                erase.receipt = receipt
                revision = receipt.revision
            }
            return finish(edit, revision: revision)
        }
        let save: PendingPageSave
        if let existing = pending.save {
            save = existing
        } else {
            save = try await store.prepare(page: id, ink: page.archive)
            guard var current = pages[id], current.pending?.edit == edit else { return false }
            current.pending?.save = save
            pages[id] = current
        }
        guard try await store.commit(save) else { return false }
        return finish(edit, revision: save.revision)
    }

    private func finish(_ edit: Edit, revision: UInt64) -> Bool {
        let id = edit.pageID
        guard var current = pages[id] else { return false }
        current.revision = revision
        if current.pending?.edit == edit { current.pending = nil }
        pages[id] = current
        return true
    }

    @discardableResult
    func retry(_ id: UUID) async throws -> Bool {
        guard let edit = pages[id]?.pending?.edit else { return false }
        return try await persist(edit)
    }
}
