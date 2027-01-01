import Foundation

/// Delivery owns one of these alongside its existing serialized writer. Return
/// nil during edits, saving, failure, unsettled contact or loss of ownership.
/// A visit changes on every activation, including re-entry to the same page.
@MainActor
protocol NotebookRouteOwner: AnyObject {
    var committedLocation: NotebookRoutes.Location? { get }

    /// Run inside the writer's input fence. Recheck admitted() after loading
    /// and immediately before committing. Only a definite non-write can be
    /// refused. Throw on uncertainty and keep the writer fenced for recovery.
    func apply(_ request: NotebookRoutes.Request,
               admitted: @MainActor () -> Bool) async throws -> NotebookRoutes.Acknowledgment
}

@MainActor
final class NotebookRoutes {
    struct Page: PageSwipeEdit {
        let book, pageID, session: UUID
        let order: [UUID]
        let revision: UInt64

        var valid: Bool { order.contains(pageID) && Set(order).count == order.count }
    }

    enum Location: Equatable {
        case library(SavedShelf)
        case page(Page)

        var visit: UUID {
            switch self {
            case .library(let shelf): return shelf.visit
            case .page(let page): return page.session
            }
        }
    }

    enum Request: Equatable {
        case openNotebook(SavedShelf, folder: UUID?, book: UUID, page: UUID)
        case returnToLibrary(Page)
        case openPage(Page, UUID)
        case append(Page)
    }

    enum Acknowledgment {
        case refused
        case selected
        case blank(UUID)
    }

    enum Result: Equatable { case ignored, refused, selected, reconcile }
    typealias Swipe = PageSwipe<Page>
    private weak var owner: (any NotebookRouteOwner)?
    private var swipe = Swipe(allowCreation: true)
    private var tracking: (Swipe.Token, Page)?
    private var releasing: Contact?
    // Retain identifiers only, for this writer's lifetime. Equal bytes on
    // A → B → A must never make a control from the first A usable again.
    private var retired = Set<UUID>()
    private var epoch = UUID()
    private(set) var busy = false
    private(set) var needsRecovery = false

    init(owner: any NotebookRouteOwner) { self.owner = owner }

    private var available: Bool { !busy && !needsRecovery && !Task.isCancelled }

    // The Exact component passes four strings captured by the displayed action.
    // Only the empty string means root. A malformed folder is never a shortcut.
    func openNotebook(visit: String, folder: String, book: String, page: String) async -> Result {
        guard available, case let .library(shelf)? = owner?.committedLocation,
              shelf.visit.uuidString == visit, let bookID = UUID(uuidString: book),
              let pageID = UUID(uuidString: page) else { return .ignored }
        let folderID = UUID(uuidString: folder)
        guard folder.isEmpty || folderID != nil,
              shelf.allows(folder: folderID, book: bookID, page: pageID) else { return .refused }
        return await send(.openNotebook(shelf, folder: folderID, book: bookID, page: pageID), from: .library(shelf))
    }

    func returnToLibrary(from page: Page) async -> Result {
        await send(.returnToLibrary(page), from: .page(page))
    }

    /// The existing Pages control also uses this gate. A refused action leaves
    /// the list open. The owner dismisses it only on .selected.
    func openPage(_ id: UUID, from page: Page) async -> Result {
        guard page.order.contains(id), id != page.pageID else { return .ignored }
        return await send(.openPage(page, id), from: .page(page))
    }

    /// The input owner must report every transient contact, zoom, save, layout
    /// or selection conflict, even when it resolves before the finger lifts.
    func interrupt() {
        epoch = UUID()
        if let (token, _) = tracking { swipe.cancel(token) }
        tracking = nil
    }

    struct Contact {
        let displayed: Page
        let viewport: PaperViewport
        let horizontalPanRoom: CGFloat
        let singleDirectFinger: Bool
        let pencilIdle: Bool

        fileprivate func repeats(_ held: Contact) -> Bool {
            singleDirectFinger && pencilIdle && horizontalPanRoom == 0 &&
                displayed == held.displayed && viewport.pageID == held.viewport.pageID &&
                viewport.frame == held.viewport.frame
        }

        fileprivate func context(_ page: Page) -> Swipe.Context {
            Swipe.Context(session: page.session, pages: page.order, viewport: viewport,
                          ink: .saved(page), pencilIdle: pencilIdle, navigationIdle: true,
                          horizontalPanRoom: horizontalPanRoom)
        }
    }

    func begin(at point: CGPoint, contact: Contact) -> Swipe.Token? {
        // A second finger release cannot enqueue a second turn. A known
        // conflict before admission must revoke the first, even if transient.
        if let releasing {
            if !contact.repeats(releasing) { interrupt() }
            return nil
        }
        if tracking != nil {
            interrupt()
            return nil
        }
        guard available, case let .page(page)? = owner?.committedLocation, page.valid,
              !retired.contains(page.session), contact.displayed == page,
              let token = swipe.begin(at: point, singleDirectFinger: contact.singleDirectFinger,
                                     in: contact.context(page)) else { return nil }
        tracking = (token, page)
        return token
    }

    func preview(_ token: Swipe.Token, at point: CGPoint, contact: Contact) -> (offset: CGFloat, index: Int, ready: Bool)? {
        guard let (held, page) = tracking, held == token, available,
              contact.singleDirectFinger, contact.displayed == page else { return nil }
        return swipe.preview(token, at: point, in: contact.context(page))
    }

    func release(_ token: Swipe.Token, at point: CGPoint, contact: Contact) async -> Result {
        guard let (held, page) = tracking, held == token else { return .ignored }
        tracking = nil
        guard available, contact.displayed == page, owner?.committedLocation == .page(page) else {
            swipe.cancel(token)
            return .refused
        }
        releasing = contact
        defer { releasing = nil }
        switch swipe.release(token, at: point, singleDirectFinger: contact.singleDirectFinger,
                             in: contact.context(page)) {
        case .open(let destination):
            return await openPage(destination, from: page)
        case .requestCreation(let source, let issued) where issued == token && source == page.order.last:
            let outcome = await send(.append(page), from: .page(page))
            if outcome != .reconcile { swipe.finishCreation(token, published: outcome == .selected) }
            if outcome == .selected { swipe = Swipe(allowCreation: true) }
            return outcome
        default:
            return .ignored
        }
    }

    private func send(_ request: Request, from source: Location) async -> Result {
        guard available, let owner, owner.committedLocation == source else { return .ignored }
        if retired.contains(source.visit) {
            needsRecovery = true
            return .reconcile
        }
        if case .page(let page) = source, !page.valid { return .refused }
        interrupt()
        let turn = epoch
        busy = true
        defer { busy = false }
        do {
            let reply = try await owner.apply(request) {
                !Task.isCancelled && self.epoch == turn && owner.committedLocation == source
            }
            if case .refused = reply, owner.committedLocation == source { return .refused }
            if turn == epoch, !Task.isCancelled, let live = owner.committedLocation,
               !retired.contains(live.visit), confirms(reply, for: request, at: live) {
                retired.insert(source.visit)
                return .selected
            }
        } catch {
            // A write may already have taken effect. Never reissue an append.
        }
        needsRecovery = true
        return .reconcile
    }

    private func confirms(_ reply: Acknowledgment, for request: Request, at state: Location) -> Bool {
        switch (request, reply, state) {
        case let (.openNotebook(shelf, _, book, page), .selected, .page(now)):
            return now.valid && now.session != shelf.visit && now.book == book && now.pageID == page &&
                now.order == shelf.items.first(where: { $0.id == book })?.pageIDs
        case let (.returnToLibrary(old), .selected, .library(shelf)):
            return shelf.visit != old.session && shelf.recent == old.book &&
                shelf.allows(folder: nil, book: old.book, page: old.pageID) &&
                shelf.items.first(where: { $0.id == old.book })?.pageIDs == old.order
        case let (.openPage(old, target), .selected, .page(now)):
            return now.book == old.book && now.session != old.session && now.order == old.order && now.pageID == target
        case let (.append(old), .blank(id), .page(now)):
            return now.book == old.book && now.session != old.session && now.pageID == id &&
                now.revision == 0 && !old.order.contains(id) && now.order == old.order + [id]
        default: return false
        }
    }
}
