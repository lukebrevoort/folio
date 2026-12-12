import Foundation

/// Private metadata only. No titles, paths, session tokens, or drawing bytes.
struct BoardLink: Equatable, Sendable {
    struct Notebook: Hashable, Codable, Sendable { let id: UUID }
    struct Page: Hashable, Codable, Sendable { let id: UUID }
    struct Board: Hashable, Codable, Sendable { let id: UUID }

    struct Point: Equatable, Sendable {
        let x: Double
        let y: Double

        init?(x: Double, y: Double) {
            // Match FreeformViewport world space. The camera must also fit at load time.
            let extent = 1_073_741_824.0
            guard abs(x) <= extent, abs(y) <= extent else { return nil }
            self.x = x
            self.y = y
        }
    }

    let notebook: Notebook
    let page: Page
    let board: Board
    let point: Point

    init?(notebook: Notebook, page: Page, board: Board, point: Point) {
        guard Set([notebook.id, page.id, board.id]).count == 3 else { return nil }
        self.notebook = notebook
        self.page = page
        self.board = board
        self.point = point
    }

    private struct Record: Codable {
        let version: Int
        let notebook: Notebook
        let page: Page
        let board: Board
        let x: Double
        let y: Double
    }

    func record() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(Record(version: 1, notebook: notebook, page: page,
                                         board: board, x: point.x, y: point.y))
    }

    init?(record: Data) {
        guard record.count <= 4096,
              let value = try? PropertyListDecoder().decode(Record.self, from: record),
              value.version == 1, let point = Point(x: value.x, y: value.y) else { return nil }
        self.init(notebook: value.notebook, page: value.page, board: value.board, point: point)
    }

    enum Surface: Equatable, Sendable {
        case page(Page)
        case board(Board)
    }

    struct Destination: Equatable, Sendable {
        let notebook: Notebook
        let surface: Surface
        let center: Point?
    }

    /// Built from trusted current membership, never from the link's own claims.
    struct Membership: Sendable {
        let pageOwners: [Page: Notebook]
        let boardOwners: [Board: Notebook]
    }

    struct Source: Equatable, Sendable {
        let notebook: Notebook
        let surface: Surface
        let session: UUID
        let revision: UInt64
        let durableRevision: UInt64?
    }

    private func resolve(_ source: Source, in membership: Membership) -> Destination? {
        guard source.notebook == notebook, source.durableRevision == source.revision,
              membership.pageOwners[page] == notebook,
              membership.boardOwners[board] == notebook else { return nil }
        switch source.surface {
        case .page(page):
            return Destination(notebook: notebook, surface: .board(board), center: point)
        case .board(board):
            return Destination(notebook: notebook, surface: .page(page), center: nil)
        default:
            return nil
        }
    }

    /// One per writer. A replacement request invalidates the prior preparation.
    @MainActor final class Resolver {
        struct Request {
            fileprivate let id: UUID
            let destination: Destination
        }

        private var pending: (id: UUID, link: BoardLink, source: Source)?

        func begin(_ link: BoardLink, from source: Source, current: Source, in membership: Membership) -> Request? {
            pending = nil
            guard current == source, let destination = link.resolve(source, in: membership) else { return nil }
            let id = UUID()
            pending = (id, link, source)
            return Request(id: id, destination: destination)
        }

        func cancel() { pending = nil }

        /// Only return a route for the actual read-only load, once, with fresh state.
        func finish(_ request: Request, loaded: Destination?, current: Source,
                    in membership: Membership) -> Destination? {
            guard let work = pending, work.id == request.id else { return nil }
            pending = nil
            guard current == work.source, let loaded, loaded == request.destination,
                  work.link.resolve(current, in: membership) == loaded else { return nil }
            return loaded
        }
    }
}
