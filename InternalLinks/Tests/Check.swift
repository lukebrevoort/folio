import Foundation

@main @MainActor
struct Check {
    typealias Link = BoardLink
    static var count = 0

    static func check(_ value: Bool, line: UInt = #line) {
        precondition(value, "Check failed at line \(line)")
        count += 1
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[2])
        let store = try LibraryStore(directory: root)
        let record = root.appendingPathComponent("link")
        let boards = root.appendingPathComponent("board-membership")
        let point = Link.Point(x: -71.125, y: 0.1)!
        if CommandLine.arguments[1] == "seed" {
            let folder = try await store.apply(.create(.folder, title: "Studio", parentID: nil)).itemID
            let book = try await store.apply(.create(.notebook, title: "Draft", parentID: nil)).itemID
            let page = UUID(), board = UUID()
            try await store.apply(.appendPage(page, notebookID: book))
            let link = Link(notebook: .init(id: book), page: .init(id: page),
                            board: .init(id: board), point: point)!
            try link.record().write(to: record)
            try PropertyListEncoder().encode([board, book]).write(to: boards)
            try Data([1, 2, 3]).write(to: root.appendingPathComponent(page.uuidString))
            try Data([4, 5, 6]).write(to: root.appendingPathComponent(board.uuidString))
            try await store.apply(.rename(book, title: "Atlas"))
            try await store.apply(.move(book, parentID: folder))
            let extra = UUID()
            try await store.apply(.appendPage(extra, notebookID: book))
            try await store.apply(.reorderPage(extra, notebookID: book, toIndex: 0))
            return
        }

        let bytes = try Data(contentsOf: record)
        let link = Link(record: bytes)!
        let items = await store.snapshot().items
        let book = items.first { $0.kind == .notebook }!
        let ids = try PropertyListDecoder().decode([UUID].self, from: Data(contentsOf: boards))
        let owner = Link.Notebook(id: book.id), other = Link.Notebook(id: UUID())
        let page = Link.Page(id: book.pageIDs[1]), board = Link.Board(id: ids[0])
        check(book.title == "Atlas" && book.parentID == items.first { $0.kind == .folder }!.id)
        check(link.page == page && link.board == board && link.notebook == owner)
        check(link.point.x.bitPattern == point.x.bitPattern && link.point.y.bitPattern == point.y.bitPattern)
        let membership = Link.Membership(pageOwners: [page: owner], boardOwners: [board: .init(id: ids[1])])
        let session = UUID()
        func source(_ surface: Link.Surface, book: Link.Notebook = owner, token: UUID = session,
                    revision: UInt64 = 4, saved: UInt64? = 4) -> Link.Source {
            .init(notebook: book, surface: surface, session: token, revision: revision, durableRevision: saved)
        }
        let start = source(.page(page))
        let end = source(.board(board), token: UUID())
        let forward = Link.Destination(notebook: owner, surface: .board(board), center: point)
        let back = Link.Destination(notebook: owner, surface: .page(page), center: nil)
        let resolver = Link.Resolver()
        func begin() -> Link.Resolver.Request {
            resolver.begin(link, from: start, current: start, in: membership)!
        }
        func finish(_ request: Link.Resolver.Request, _ loaded: Link.Destination? = forward,
                    current: Link.Source = start, members: Link.Membership = membership) -> Link.Destination? {
            resolver.finish(request, loaded: loaded, current: current, in: members)
        }
        let request = begin()
        check(request.destination == forward && finish(request) == forward)
        check(finish(request) == nil)
        let reverse = resolver.begin(link, from: end, current: end, in: membership)!
        check(reverse.destination == back && finish(reverse, back, current: end) == back)

        for bad in [source(.page(page), book: other), source(.page(.init(id: book.pageIDs[0]))),
                    source(.board(.init(id: UUID()))), source(.page(page), saved: nil),
                    source(.page(page), saved: 3), source(.page(page), saved: 5)] {
            check(resolver.begin(link, from: bad, current: bad, in: membership) == nil)
        }
        for changed in [source(.page(page), token: UUID()), source(.page(page), revision: 5, saved: 5),
                        source(.page(page), revision: 5), end] {
            check(resolver.begin(link, from: start, current: changed, in: membership) == nil)
            let pending = begin()
            check(finish(pending, current: changed) == nil && finish(pending) == nil)
        }
        for bad in [Link.Membership(pageOwners: [:], boardOwners: [board: owner]),
                    .init(pageOwners: [page: owner], boardOwners: [:]),
                    .init(pageOwners: [page: other], boardOwners: [board: owner]),
                    .init(pageOwners: [page: owner], boardOwners: [board: other])] {
            check(resolver.begin(link, from: start, current: start, in: bad) == nil)
            check(finish(begin(), members: bad) == nil)
            let returning = resolver.begin(link, from: end, current: end, in: membership)!
            check(finish(returning, back, current: end, members: bad) == nil)
        }
        for bad: Link.Destination? in [nil, back, .init(notebook: other, surface: .board(board), center: point),
                                       .init(notebook: owner, surface: .board(.init(id: UUID())), center: point),
                                       .init(notebook: owner, surface: .board(board), center: .init(x: 0, y: 0))] {
            let pending = begin()
            check(finish(pending, bad) == nil && finish(pending) == nil)
        }
        let cancelled = begin()
        resolver.cancel()
        check(finish(cancelled) == nil)
        let old = begin(), newest = begin()
        check(finish(old) == nil && finish(newest) == forward)
        check(Link(notebook: owner, page: page, board: .init(id: page.id), point: point) == nil)
        check(Link(record: bytes.dropLast()) == nil && Link(record: Data(count: 4097)) == nil)
        let plist = try PropertyListSerialization.propertyList(from: bytes, format: nil) as! [String: Any]
        func invalid(_ key: String, _ value: Any) throws -> Bool {
            var copy = plist
            copy[key] = value
            return Link(record: try PropertyListSerialization.data(fromPropertyList: copy,
                                                                    format: .binary, options: 0)) == nil
        }
        check(try invalid("version", 2))
        check(try invalid("board", plist["page"]!))
        check(Link.Point(x: -1_073_741_824, y: 1_073_741_824) != nil)
        for bad in [Double.nan, .infinity, -.infinity, 1_073_741_824.0.nextUp, -1_073_741_824.0.nextUp] {
            check(Link.Point(x: bad, y: 0) == nil && Link.Point(x: 0, y: bad) == nil)
            check(try invalid("x", bad))
            check(try invalid("y", bad))
        }
        print("\(count) portable link checks passed after process restart")
    }
}
