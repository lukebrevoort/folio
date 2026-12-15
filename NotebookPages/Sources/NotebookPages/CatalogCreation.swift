import Foundation
#if SWIFT_PACKAGE
import FolioLibrary
#endif

/// One per Library host, borrowing its existing NotebookPages. The host serializes these
/// commands with writer activation and page append. Publication is not a reading position.
public actor CatalogCreation {
    public struct Offer: Equatable, Sendable {
        public let notebookID: UUID
        public let pageID: UUID?
        fileprivate let generation = UUID()
    }

    private let pages: NotebookPages
    private var current: (offer: Offer, snapshot: LibrarySnapshot)?
    private var busy = false

    public init(pages: NotebookPages) { self.pages = pages }

    /// Submit a title in the displayed root-to-folder path. Only [] means root.
    public func create(_ kind: LibraryItem.Kind, title: String, in path: [String],
                       expecting shown: LibrarySnapshot) async throws
        -> (placement: LibraryOutcome, firstPage: Offer?) {
        guard !busy else { throw PageCreationError.busy }
        busy = true
        defer { busy = false }
        let ids = try path.map { raw -> UUID in
            guard let id = UUID(uuidString: raw) else { throw PlacementError.invalidPath }
            return id
        }
        let placed = try await pages.place(.create(kind, title: title), in: ids, expecting: shown)
        current = nil
        guard kind == .notebook else { return (placed, nil) }
        let offer = Offer(notebookID: placed.itemID, pageID: nil)
        current = (offer, placed.snapshot)
        return (placed, offer)
    }

    /// Only for an explicitly confirmed interrupted creation. Exclude the recent notebook
    /// and every notebook with a position, including an unreachable one. Never infer an
    /// invitation from missing history or a title match.
    public func recover(_ id: UUID, expecting shown: LibrarySnapshot,
                        excluding visited: Set<UUID>) async throws -> Offer {
        guard !busy else { throw PageCreationError.busy }
        busy = true
        defer { busy = false }
        guard await pages.snapshot() == shown,
              let book = shown.items.first(where: { $0.id == id && $0.kind == .notebook })
        else { throw PageCreationError.staleCreation }
        if visited.contains(id) {
            if current?.offer.notebookID == id { current = nil }
            throw PageCreationError.staleCreation
        }
        if !book.pageIDs.isEmpty {
            guard let last = try await pages.lastCreation(),
                  last.notebookID == id, book.pageIDs == [last.pageID]
            else { throw PageCreationError.staleCreation }
        }
        let offer = Offer(notebookID: id, pageID: book.pageIDs.first)
        current = (offer, shown)
        return offer
    }

    /// Retire a dismissed invitation without cancelling its replacement.
    public func dismiss(_ offer: Offer) {
        if current?.offer == offer { current = nil }
    }

    /// Consume the host-held offer with the IDs from openFirstPage. A published first
    /// page is verified using finish on its original receipt, never another reserve.
    public func publish(_ offer: Offer, notebookID: UUID, pageID: UUID?,
                        excluding visited: Set<UUID>) async throws
        -> (notebookID: UUID, pageID: UUID, snapshot: LibrarySnapshot) {
        guard !busy else { throw PageCreationError.busy }
        guard let active = current, active.offer == offer, offer.notebookID == notebookID,
              offer.pageID == pageID else { throw PageCreationError.staleCreation }
        current = nil
        guard !visited.contains(notebookID) else { throw PageCreationError.staleCreation }
        busy = true
        defer { busy = false }
        guard await pages.snapshot() == active.snapshot else { throw PageCreationError.staleCreation }
        let ticket: PageCreation
        let previous = try await pages.lastCreation()
        if let last = previous, last.notebookID == notebookID {
            guard pageID == nil || pageID == last.pageID else { throw PageCreationError.staleCreation }
            ticket = last
        } else {
            guard pageID == nil else { throw PageCreationError.staleCreation }
            // The receipt is global. Keep it until the previous owner has a known visit.
            if let last = previous, !visited.contains(last.notebookID) { throw PageCreationError.busy }
            ticket = try await pages.reserve(in: notebookID)
        }
        let saved = try await pages.finish(ticket, initialArchive: Data())
        guard saved.items.contains(where: { $0.id == notebookID && $0.pageIDs == [ticket.pageID] })
        else { throw PageCreationError.staleCreation }
        return (notebookID, ticket.pageID, saved)
    }
}
