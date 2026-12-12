import Foundation

/// Keep one instance on the writer's serial executor. Replace the index on any
/// membership or shortcut change. Invalidate on every source or save transition.
@MainActor public final class LibraryFind {
    public struct Request: Sendable {
        public let id = UUID()
        public let query: String
        fileprivate let index: LibrarySearch
        public func run() -> Reply { Reply(id: id, rows: index.results(query)) }
    }

    public struct Reply: Sendable {
        public let id: UUID
        public let rows: [LibrarySearch.Row]
        fileprivate init(id: UUID, rows: [LibrarySearch.Row]) {
            self.id = id
            self.rows = rows
        }
    }

    public enum Save: Sendable, Equatable { case settled, pending, failed, unknown }

    private var index: LibrarySearch
    private var handoff: UUID?
    private var origin: Source?
    private var pending: UUID?
    private var visible: Reply?

    public init(index: LibrarySearch) { self.index = index }

    public func invalidate() {
        origin = nil
        handoff = nil
        pending = nil
        visible = nil
    }

    public func replace(_ index: LibrarySearch) {
        invalidate()
        self.index = index
    }

    public func begin(_ query: String, source: Source? = nil) -> Request {
        invalidate()
        origin = source
        let request = Request(query: query, index: index)
        pending = request.id
        return request
    }

    public func accept(_ reply: Reply) -> Bool {
        guard pending == reply.id else { return false }
        pending = nil
        visible = reply
        return true
    }

    /// Recheck save state synchronously at dispatch. No deferred navigation.
    public func take(_ key: String, request: UUID, save: Save) -> LibrarySearch.Destination? {
        guard let visible, visible.id == request else { return nil }
        invalidate()
        guard save == .settled, visible.rows.contains(where: { $0.key == key }) else { return nil }
        return index.resolve(key)
    }
}

extension LibraryFind {
    /// Rotate the session on every mount, including Library and same-page reopen.
    public struct Source: Equatable, Sendable {
        public let page: LibrarySearch.Page?
        public let session: UUID
        public let revision: UInt64

        public init(page: LibrarySearch.Page?, session: UUID, revision: UInt64) {
            self.page = page
            self.session = session
            self.revision = revision
        }
    }

    public enum Route: Equatable, Sendable {
        case library
        case writer(LibrarySearch.Page)
    }

    public struct Ticket: Sendable {
        public let id = UUID()
        public let route: Route
        fileprivate let source: Source
    }

    public func preparePage(_ key: String, request: UUID, source: Source, save: Save) -> Ticket? {
        guard origin == source else { return nil }
        guard case let .page(page)? = take(key, request: request, save: save) else { return nil }
        return prepare(.writer(page), source: source)
    }

    public func prepareReturn(from source: Source, current: Source, save: Save) -> Ticket? {
        guard source.page != nil, source == current, save == .settled, handoff == nil else { return nil }
        return prepare(.library, source: source)
    }

    private func prepare(_ route: Route, source: Source) -> Ticket {
        invalidate()
        let ticket = Ticket(route: route, source: source)
        handoff = ticket.id
        return ticket
    }

    /// Consume an actual read or close acknowledgement. Apply a returned route
    /// synchronously on this actor before yielding. Never retry a refused ticket.
    public func finish(_ ticket: Ticket, completion: UUID, actual: Route?,
                       current: Source, save: Save) -> Route? {
        guard handoff == ticket.id, completion == ticket.id else { return nil }
        handoff = nil
        guard ticket.source == current, save == .settled, actual == ticket.route else { return nil }
        return ticket.route
    }
}
