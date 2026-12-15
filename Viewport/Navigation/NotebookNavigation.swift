import Foundation

/// Only the selection interface is shared. Catalog books publish via NotebookPages.
@MainActor
protocol NavigationBook: AnyObject {
    var active: UUID? { get }
    var pages: InkPages { get }
    var orderedIDs: [UUID] { get }
    var paperSession: UUID { get }
    func selectForNavigation(_ id: UUID, current: () -> Bool) async throws
    func requestAppend(edit: NotebookNavigation.Edit?, revision: UInt64,
                       needsSave: Bool) async throws -> NotebookNavigation.Append
}
extension InkNotebook: NavigationBook {
    func selectForNavigation(_ id: UUID, current: () -> Bool) async throws {
        guard current() else { throw InkNotebookError.unsavedInk }
        let previous = paperSession
        try select(id)
        if paperSession == previous { renewPaperSession() }
    }

    func requestAppend(edit: NotebookNavigation.Edit?, revision: UInt64,
                       needsSave: Bool) async throws -> NotebookNavigation.Append {
        .init(refuse: {}, publish: { [self] _, _, current in
            guard current() else { throw InkNotebookError.unsavedInk }
            try await create(blank: Data(), current: current)
        })
    }
}

/// One owner for the mounted selection, inside the writer's input fence.
/// The writer supplies live state, its existing save queue and its drawing decoder.
@MainActor
final class NotebookNavigation {
    struct Edit: PageSwipeEdit {
        let original: InkPages.Edit
        let session: UUID
        var pageID: UUID { original.pageID }
    }

    // The request is captured once at release. Only a matching creation
    // decision gets the publisher, even if a save completes after cancellation.
    struct Append {
        let refuse: @MainActor () async -> Void
        let publish: @MainActor (Edit?, UInt64, () -> Bool) async throws -> Void
    }

    typealias Swipe = PageSwipe<Edit>
    struct Grid: Equatable { let id = UUID() }
    enum Refusal: Equatable { case save, stale, unavailable }
    enum Reply: Equatable {
        case ignored
        case refused(Refusal)
        case selected(UUID)
        case reconcile // No more requests until the owner reloads the authoritative notebook.
    }

    typealias Current = @MainActor () -> (any NavigationBook, Swipe.Context)?
    typealias Save = @MainActor (Edit) async throws -> Edit?
    private let live: Current
    private let save: Save
    private let decode: @MainActor (Data) throws -> Void
    private let book: any NavigationBook
    private let session, source, activation: UUID
    private let order: [UUID]
    private let swipe = Swipe(allowCreation: true)
    private var finger: (token: Swipe.Token, revision: UInt64)?
    private var generation = UUID()
    private var retired = false
    private(set) var grid: Grid?

    // A second surface must wait for detach or acknowledgment. Keep an uncertain
    // write blocked for this exact notebook object, even if its surface goes away.
    private final class Gate {
        weak var book: (any NavigationBook)?
        weak var owner: NotebookNavigation?
        var uncertain = false
        init(_ book: any NavigationBook) { self.book = book }
    }
    private static var gates: [ObjectIdentifier: Gate] = [:]
    private let gate: Gate
    private(set) var busy = false

    init?(current: @escaping Current, save: @escaping Save, decode: @escaping @MainActor (Data) throws -> Void) {
        guard let (book, context) = current(), let source = book.active,
              context.viewport.pageID == source, context.pages.contains(source),
              Self.order(in: book) == context.pages else { return nil }
        Self.gates = Self.gates.filter { $0.value.book != nil }
        let key = ObjectIdentifier(book)
        let gate = Self.gates[key] ?? Gate(book)
        guard !gate.uncertain else { return nil }
        if let owner = gate.owner, owner.busy || !owner.retired { return nil }
        Self.gates[key] = gate
        self.gate = gate
        self.book = book
        self.live = current
        self.save = save
        self.decode = decode
        session = context.session
        activation = book.paperSession
        self.source = source
        order = context.pages
        gate.owner = self
    }

    private static func order(in book: any NavigationBook) -> [UUID]? {
        let ids = book.orderedIDs
        return Set(ids).count == ids.count ? ids : nil
    }

    private struct State {
        let context: Swipe.Context
        let revision: UInt64
    }

    private func surface() -> Swipe.Context? {
        guard !retired, !Task.isCancelled, let (notebook, context) = live(), notebook === book,
              context.session == session, book.paperSession == activation, book.active == source,
              context.viewport.pageID == source, context.pages == order, Self.order(in: book) == order else { return nil }
        return context
    }

    private func current() -> State? {
        guard let context = surface(), context.pencilIdle, context.navigationIdle,
              let page = book.pages.snapshot(for: source) else { return nil }
        switch context.ink {
        case .needsCommit(let edit):
            guard edit.session == session, edit.pageID == source, book.pages.pendingPageIDs == [source] else { return nil }
        case .saved(let edit):
            if let edit, edit.session != session || edit.pageID != source { return nil }
            guard book.pages.pendingPageIDs.isEmpty else { return nil }
        case .blocked: return nil
        }
        return State(context: context, revision: page.revision)
    }

    /// Deliver transient interruptions too, even when fit or the previous selection returns.
    func interrupt() {
        generation = UUID()
        if grid != nil { grid = Grid() }
        if let finger { swipe.cancel(finger.token) }
        finger = nil
    }

    func detach() {
        interrupt()
        grid = nil
        retired = true
    }

    func begin(at point: CGPoint, singleDirectFinger: Bool) -> Swipe.Token? {
        if finger != nil {
            guard busy, singleDirectFinger, let context = surface() else {
                interrupt()
                return nil
            }
            // Let the policy observe a transient conflict during a save. A new
            // contact while the previous open is settling must not start a turn.
            if let extra = swipe.begin(at: point, singleDirectFinger: true, in: context) {
                swipe.cancel(extra)
            }
            return nil
        }
        guard !busy, grid == nil, singleDirectFinger, let state = current() else { return nil }
        if case .needsCommit(let edit) = state.context.ink,
           book.pages.pendingEdit(on: source) != edit.original { return nil }
        guard let token = swipe.begin(at: point, singleDirectFinger: true, in: state.context) else { return nil }
        finger = (token, state.revision)
        return token
    }

    private func commit(_ edit: Edit, after revision: UInt64, during request: UUID) async -> State? {
        guard let receipt = try? await save(edit), receipt == edit,
              generation == request, let state = current(), state.revision > revision,
              state.context.ink == .saved(edit) else { return nil }
        return state
    }

    func release(_ token: Swipe.Token, at point: CGPoint, singleDirectFinger: Bool) async -> Reply {
        guard !retired, !busy, let contact = finger, contact.token == token else { return .ignored }
        busy = true
        defer {
            busy = false
            finger = nil
        }
        guard var state = current() else {
            swipe.cancel(token)
            return .refused(.stale)
        }
        // Capture can finish before lift. Require this writer's latest receipt.
        // The swipe still owns the original contact, pending edit and destination.
        var committedWhileTracking: Edit?
        if state.revision != contact.revision {
            guard state.revision > contact.revision, case .saved(let edit?) = state.context.ink,
                  book.pages.savedRevision(for: edit.original) == state.revision else {
                swipe.cancel(token)
                return .refused(.stale)
            }
            committedWhileTracking = edit
        }
        let request = generation
        var decision = swipe.release(token, at: point, singleDirectFinger: singleDirectFinger,
                                     in: state.context, committedWhileTracking: committedWhileTracking)
        var append: Append?
        if swipe.pendingAppend(token) {
            let captured: Edit?
            let needsSave: Bool
            switch state.context.ink {
            case .saved(let latest): captured = latest; needsSave = false
            case .needsCommit(let draft): captured = draft; needsSave = true
            case .blocked: return .refused(.save)
            }
            do {
                append = try await book.requestAppend(edit: captured, revision: state.revision, needsSave: needsSave)
            } catch {
                swipe.cancel(token)
                swipe.finishCreation(token, published: false)
                return .refused(.stale)
            }
        }
        if case .requestCommit(let edit) = decision {
            guard generation == request, !Task.isCancelled,
                  let saved = await commit(edit, after: state.revision, during: request) else {
                await append?.refuse()
                swipe.cancel(token)
                return generation == request ? .refused(.save) : .ignored
            }
            state = saved
            decision = swipe.complete(token, committed: edit, in: saved.context)
        }
        if append != nil, !swipe.pendingAppend(token) {
            await append?.refuse()
            return .ignored
        }
        switch decision {
        case .open(let id):
            return await open(id, revision: nil, from: state, during: request)
        case .requestCreation(let after, let issued):
            guard let append, after == source, order.last == source, issued == token,
                  case .saved(let edit) = state.context.ink, valid(state, during: request) else {
                await append?.refuse()
                swipe.finishCreation(issued, published: false)
                return .refused(.stale)
            }
            do {
                try await append.publish(edit, state.revision, { self.valid(state, during: request) })
            } catch { return uncertain() }
            guard let added = book.active, !order.contains(added), Self.order(in: book) == order + [added],
                  let blank = book.pages.snapshot(for: added), blank.archive.isEmpty, blank.revision == 0,
                  book.pages.pendingPageIDs.isEmpty else { return uncertain() }
            swipe.finishCreation(issued, published: true)
            return acknowledge(added, during: request)
        case .refuse, .requestCommit: return .ignored
        }
    }

    func presentPages() -> Grid? {
        guard !busy, grid == nil, surface() != nil else { return nil }
        interrupt()
        grid = Grid()
        return grid
    }

    func dismiss(_ ticket: Grid) {
        guard ticket == grid else { return }
        interrupt()
        grid = nil
    }

    /// A refusal keeps Pages open and rotates its ticket. Rebind the grid before retrying.
    func choose(_ id: UUID, revision: UInt64, in ticket: Grid) async -> Reply {
        guard !retired, !busy, ticket == grid else { return .ignored }
        busy = true
        defer {
            busy = false
            if grid == ticket { grid = Grid() }
        }
        let request = generation
        guard order.contains(id) else { return .refused(.unavailable) }
        if let shown = book.pages.snapshot(for: id), shown.revision != revision { return .refused(.stale) }
        guard let state = current() else { return surface() == nil ? .refused(.stale) : .refused(.save) }
        return await open(id, revision: revision, from: state, during: request)
    }

    private func unchanged(_ initial: State, during request: UUID) -> Bool {
        guard request == generation, let now = current() else { return false }
        return now.context.ink == initial.context.ink && now.revision == initial.revision &&
            now.context.viewport.frame == initial.context.viewport.frame &&
            now.context.horizontalPanRoom == initial.context.horizontalPanRoom
    }

    private func valid(_ saved: State, during request: UUID) -> Bool {
        guard case .saved = saved.context.ink else { return false }
        return unchanged(saved, during: request)
    }

    private func open(_ id: UUID, revision: UInt64?, from initial: State, during request: UUID) async -> Reply {
        guard order.contains(id), unchanged(initial, during: request) else { return .refused(.stale) }
        // A cold destination must pass the same checks as a cached thumbnail
        // before the tap can cause even a source save.
        let target: InkPages.Snapshot
        do {
            target = try await book.pages.open(id)
            guard request == generation, !Task.isCancelled else { return .ignored }
            guard revision == nil || target.revision == revision, !target.pending else { return .refused(.stale) }
            try decode(target.archive)
        } catch {
            return generation == request ? .refused(.unavailable) : .ignored
        }
        guard unchanged(initial, during: request) else {
            return generation == request ? .refused(.stale) : .ignored
        }
        var saved = initial
        if case .needsCommit(let edit) = initial.context.ink {
            guard let receipt = await commit(edit, after: initial.revision, during: request) else {
                return generation == request ? .refused(.save) : .ignored
            }
            saved = receipt
        }
        guard valid(saved, during: request),
              book.pages.snapshot(for: id)?.revision == target.revision else {
            return generation == request ? .refused(.stale) : .ignored
        }
        do { try await book.selectForNavigation(id, current: { self.valid(saved, during: request) }) }
        catch { return uncertain() }
        guard book.active == id else { return uncertain() }
        return acknowledge(id, during: request)
    }

    private func acknowledge(_ id: UUID, during request: UUID) -> Reply {
        guard generation == request, !Task.isCancelled else { return uncertain() }
        retired = true
        grid = nil
        return .selected(id)
    }

    private func uncertain() -> Reply {
        gate.uncertain = true
        retired = true
        return .reconcile
    }
}
