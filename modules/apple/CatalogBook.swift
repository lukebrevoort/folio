import Foundation

/// A published catalog selection owns a single store. Navigation changes the visit,
/// never the writer, its page cache, or the identity of a pending edit.
@MainActor
final class CatalogBook: WritingBook {
    typealias Visit = NotebookPages.Visit
    private let catalog: NotebookPages
    private let positions: ReadingPositions
    private var binding: Visit
    let pages: InkPages
    var id: UUID { binding.notebookID }
    var active: UUID? { binding.pageID }
    var orderedIDs: [UUID] { binding.order }
    var paperSession: UUID { binding.id }
    var tool: PenSettings { positions.tool(in: id) }

    init(_ visit: Visit, catalog: NotebookPages, positions: ReadingPositions) {
        binding = visit
        self.catalog = catalog
        self.positions = positions
        pages = InkPages(store: visit.store)
    }

    func updateTool(_ tool: PenSettings) throws {
        try positions.record(id, page: binding.pageID, tool: tool)
    }

    func detach() async throws {
        guard pages.pendingPageIDs.isEmpty else { throw InkNotebookError.unsavedInk }
        try await catalog.detach(binding)
    }

    func selectForNavigation(_ page: UUID, current: () -> Bool) async throws {
        guard current(), orderedIDs.contains(page), pages.pendingPageIDs.isEmpty,
              pages.snapshot(for: page) != nil else { throw ActivationError.stale }
        _ = try await pages.committedPage(page)
        guard current() else { throw ActivationError.stale }
        try await detach()
        try await bind(page, order: orderedIDs, current: current)
    }

    private func bind(_ page: UUID, order: [UUID], current: () -> Bool) async throws {
        let source = binding
        guard current(), pages.pendingPageIDs.isEmpty else { throw ActivationError.recovery }
        let next = try await catalog.openWritingVisit(in: id, page: page, order: order)
        do {
            guard next.store === source.store, next.id != source.id, next.notebookID == id,
                  next.pageID == page, next.order == order, binding === source,
                  let stored = try? await pages.committedPage(page), stored.id == page,
                  current(), pages.pendingPageIDs.isEmpty else { throw ActivationError.recovery }
            try positions.record(id, page: page, tool: tool)
            binding = next
        } catch {
            try await catalog.detach(next)
            throw ActivationError.recovery
        }
    }

    private func selectPublished(_ reply: NotebookPages.PublishedBlank, from source: Visit,
                                 current: () -> Bool) async throws {
        let added = reply.ticket.pageID
        guard binding === source, current(), reply.visitID == source.id, reply.ticket.notebookID == id,
              !source.order.contains(added), reply.order == source.order + [added],
              pages.pendingPageIDs.isEmpty else { throw ActivationError.recovery }
        let blank = try await pages.open(added)
        guard blank.revision == 0, blank.archive.isEmpty, !blank.pending else { throw ActivationError.recovery }
        // Publication has already detached the source inside NotebookPages.
        try await bind(added, order: reply.order, current: current)
    }

    /// The organizer has its own single-use grid ticket. Preserve a retryable
    /// refusal only when the catalog and creation receipt stayed unchanged.
    func addFromOrganizer(current: () -> Bool) async throws {
        let source = binding
        let prior = try await catalog.lastCreation()
        if let prior, positions.page(in: prior.notebookID) == nil { throw PageCreationError.busy }
        let saved = try await pages.committedPage(source.pageID)
        guard current(), binding === source, pages.pendingPageIDs.isEmpty else { throw ActivationError.stale }
        let reply: NotebookPages.PublishedBlank
        do {
            reply = try await catalog.addFromOrganizer(in: source, savedRevision: saved.revision)
        } catch {
            let state = await catalog.snapshot()
            guard let unchanged = try? await catalog.lastCreation() == prior, unchanged,
                  state.items.first(where: { $0.id == id })?.pageIDs == source.order,
                  prior.map({ old in state.items.contains { $0.id == old.notebookID && $0.pageIDs.contains(old.pageID) } }) ?? true
            else { throw ActivationError.recovery }
            throw error
        }
        do { try await selectPublished(reply, from: source, current: current) }
        catch { throw ActivationError.recovery }
    }

    private struct Captured: CatalogSwipeEdit, PageSwipeEdit {
        let notebookID: UUID
        let edit: NotebookNavigation.Edit
        let startingRevision: UInt64
        var session: UUID { edit.session }
        var pageID: UUID { edit.original.pageID }
    }

    func requestAppend(edit: NotebookNavigation.Edit?, revision: UInt64,
                       needsSave: Bool) async throws -> NotebookNavigation.Append {
        let source = binding
        // lastCreation is global. Keep an interrupted first open recoverable
        // even when an already-positioned peer can still be edited.
        if let last = try await catalog.lastCreation(), positions.page(in: last.notebookID) == nil {
            throw PageCreationError.busy
        }
        let captured = edit.map { Captured(notebookID: id, edit: $0, startingRevision: revision) }
        let request = try await catalog.requestBlank(in: source, after: source.pageID, edit: captured,
                                                     revision: revision, needsSave: needsSave)
        let refuse: @MainActor () async -> Void = { [catalog] in
            _ = try? await catalog.publishBlank(request, in: source, savedEdit: nil, savedRevision: nil)
        }
        return .init(refuse: refuse, publish: { [self] saved, updated, current in
            let stored = try? await pages.committedPage(source.pageID)
            guard current(), binding === source, pages.pendingPageIDs.isEmpty, saved == edit,
                  stored?.revision == updated, pages.snapshot(for: source.pageID)?.revision == updated,
                  saved.map({ pages.savedRevision(for: $0.original) == updated }) ?? !needsSave else {
                await refuse()
                throw ActivationError.stale
            }
            let acknowledged = saved.map { Captured(notebookID: id, edit: $0, startingRevision: revision) }
            let reply = try await catalog.publishBlank(request, in: source, savedEdit: acknowledged,
                                                        savedRevision: updated)
            try await selectPublished(reply, from: source, current: current)
        })
    }
}
