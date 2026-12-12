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
    private var pending: UUID?
    private var visible: Reply?

    public init(index: LibrarySearch) { self.index = index }

    public func invalidate() {
        pending = nil
        visible = nil
    }

    public func replace(_ index: LibrarySearch) {
        invalidate()
        self.index = index
    }

    public func begin(_ query: String) -> Request {
        invalidate()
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
