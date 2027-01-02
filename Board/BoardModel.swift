import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

enum BoardFault: Error { case invalid, stale, limit, busy }

struct BoardMark: Codable, Equatable, Identifiable {
    enum Color: String, Codable { case ink, oxide, teal }
    private(set) var id = UUID()
    var points: [CGPoint]
    let color: Color
    var width: CGFloat { 3 }

    var bounds: CGRect {
        guard let p = points.first else { return .null }
        var box = CGRect(origin: p, size: .zero)
        for point in points.dropFirst() { box = box.union(CGRect(origin: point, size: .zero)) }
        return box.insetBy(dx: -width / 2, dy: -width / 2)
    }

    func touches(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        guard var a = points.first else { return false }
        let radius = tolerance + width / 2
        for b in points {
            let dx = b.x - a.x
            let dy = b.y - a.y
            let dot = (p.x - a.x) * dx + (p.y - a.y) * dy
            let denominator = dx * dx + dy * dy
            let t = denominator == 0 ? 0 : min(1, max(0, dot / denominator))
            if hypot(p.x - a.x - t * dx, p.y - a.y - t * dy) <= radius { return true }
            a = b
        }
        return false
    }

    func translated(by delta: CGPoint) -> Self {
        var result = self
        result.points = points.map { CGPoint(x: $0.x + delta.x, y: $0.y + delta.y) }
        return result
    }
}

struct BoardCamera: Codable, Equatable {
    private(set) var center = CGPoint.zero
    private(set) var scale: CGFloat = 1
    static let range: ClosedRange<CGFloat> = (1.0 / 1024)...16
    var valid: Bool { Self.range.contains(scale) && BoardDocument.contains(center) }

    func world(_ p: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: center.x + (p.x - size.width / 2) / scale, y: center.y + (p.y - size.height / 2) / scale)
    }

    func screen(_ p: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: (p.x - center.x) * scale + size.width / 2, y: (p.y - center.y) * scale + size.height / 2)
    }

    func project(_ box: CGRect, _ size: CGSize) -> CGRect {
        CGRect(
            origin: screen(box.origin, size),
            size: CGSize(width: box.width * scale, height: box.height * scale))
    }

    mutating func jump(_ p: CGPoint) {
        guard p.x.isFinite, p.y.isFinite else { return }
        let limit = BoardDocument.limit
        center = CGPoint(x: min(limit, max(-limit, p.x)), y: min(limit, max(-limit, p.y)))
    }

    mutating func pan(_ delta: CGPoint) {
        jump(CGPoint(x: center.x - delta.x / scale, y: center.y - delta.y / scale))
    }

    mutating func zoom(by factor: CGFloat, at anchor: CGPoint, size: CGSize) {
        guard factor.isFinite, factor > 0 else { return }
        let fixed = world(anchor, size)
        scale = min(Self.range.upperBound, max(Self.range.lowerBound, scale * factor))
        jump(
            CGPoint(
                x: fixed.x - (anchor.x - size.width / 2) / scale,
                y: fixed.y - (anchor.y - size.height / 2) / scale))
    }

    // A minimap may show more than the entire reachable world at minimum zoom.
    // This projection is never a persisted editing camera.
    static func overview(_ box: CGRect, _ size: CGSize) -> Self {
        var projection = Self()
        projection.center = CGPoint(x: box.midX, y: box.midY)
        projection.scale = min((size.width - 8) / max(1, box.width), (size.height - 8) / max(1, box.height))
        return projection
    }

    mutating func fit(_ box: CGRect, _ size: CGSize, margin: CGFloat = 24) {
        guard !box.isNull else {
            self = Self()
            return
        }
        let ratio = min(
            (size.width - 2 * margin) / max(1, box.width), (size.height - 2 * margin) / max(1, box.height))
        scale = max(Self.range.lowerBound, min(2, ratio))
        jump(CGPoint(x: box.midX, y: box.midY))
    }
}

struct BoardDocument: Codable, Identifiable, Equatable {
    static let limit: CGFloat = 32768
    private(set) var format = 1
    private var links: [BoardLink]? = nil
    var cards: [BoardLink] { links ?? [] }
    // A v1 reader must refuse to round-trip files with fields it cannot represent.
    fileprivate mutating func setCards(_ value: [BoardLink]) {
        format = 2
        links = value
    }
    init(title: String) { self.title = title }
    private(set) var id = UUID()
    var title: String
    var revision: UInt64 = 0
    var camera = BoardCamera()
    var marks: [BoardMark] = []

    static func contains(_ p: CGPoint) -> Bool { abs(p.x) <= limit && abs(p.y) <= limit }
    var bounds: CGRect {
        marks.reduce(cards.reduce(CGRect.null) { $0.union($1.region) }) { $0.union($1.bounds) }
    }
    func hit(_ point: CGPoint, tolerance: CGFloat) -> UUID? {
        marks.last { $0.touches(point, tolerance: tolerance) }?.id
    }

    func validate() throws {
        guard (format == 1 && links == nil) || (format == 2 && links != nil),
            cards.count <= 128, Set(cards.map(\.id)).count == cards.count,
            cards.allSatisfy({ $0.valid }), camera.valid,
            !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            title.count <= 100, Set(marks.map(\.id)).count == marks.count
        else { throw BoardFault.invalid }
        guard marks.count <= 4096, marks.reduce(0, { $0 + $1.points.count }) <= 100_000,
            marks.allSatisfy({ !$0.points.isEmpty && $0.points.allSatisfy(Self.contains) })
        else {
            throw BoardFault.limit
        }
    }
}

struct BoardEditor {
    private(set) var document: BoardDocument
    private var past = [BoardDocument](), future = [BoardDocument]()
    private var drag: (index: Int, source: BoardMark)?
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }
    init(document: BoardDocument) { self.document = document }
    // An older write can finish after the next stroke. Never replace live marks.
    mutating func acknowledge(_ saved: BoardDocument) throws {
        guard saved.id == document.id, saved.revision > document.revision,
            saved.revision - document.revision == 1
        else { throw BoardFault.stale }
        document.revision = saved.revision
        document.camera = saved.camera
    }
    private mutating func commit(_ marks: [BoardMark]) throws {
        var candidate = document
        candidate.marks = marks
        try record(candidate)
    }
    mutating func attach(_ link: BoardLink) throws {
        cancel()
        var candidate = document
        candidate.setCards(candidate.cards + [link])
        try record(candidate)
    }
    mutating func detach(_ id: UUID) throws {
        cancel()
        var candidate = document
        guard candidate.cards.contains(where: { $0.id == id }) else { throw BoardFault.invalid }
        candidate.setCards(candidate.cards.filter { $0.id != id })
        try record(candidate)
    }
    private mutating func record(_ candidate: BoardDocument) throws {
        try candidate.validate()
        past.append(document)
        if past.count > 32 { past.removeFirst() }
        future.removeAll()
        document = candidate
    }
    mutating func append(_ mark: BoardMark) throws {
        cancel()
        try commit(document.marks + [mark])
    }
    mutating func beginMove(_ id: UUID) {
        cancel()
        if let i = document.marks.firstIndex(where: { $0.id == id }) { drag = (i, document.marks[i]) }
    }
    mutating func previewMove(_ delta: CGPoint) {
        guard let drag else { return }
        document.marks[drag.index] = drag.source.translated(by: delta)
    }
    mutating func cancel() {
        if let drag { document.marks[drag.index] = drag.source }
        drag = nil
    }
    mutating func finishMove() throws {
        guard drag != nil else { return }
        let moved = document.marks
        cancel()
        if moved != document.marks { try commit(moved) }
    }
    mutating func undo() {
        cancel()
        if let prior = past.popLast() {
            future.append(document)
            document.marks = prior.marks
            if document.format == 2 || prior.format == 2 { document.setCards(prior.cards) }
        }
    }
    mutating func redo() {
        cancel()
        if let prior = future.popLast() {
            past.append(document)
            document.marks = prior.marks
            if document.format == 2 || prior.format == 2 { document.setCards(prior.cards) }
        }
    }
}

struct BoardLink: Codable, Identifiable, Equatable {
    private(set) var id = UUID()
    let book, page: UUID
    let region: CGRect
    var valid: Bool {
        region.size.width > 0 && region.size.height > 0 && BoardDocument.contains(region.origin)
            && BoardDocument.contains(CGPoint(x: region.maxX, y: region.maxY))
    }
}

// A transient projection only. Never serialize titles, ordinals, thumbnails or archives.
struct BoardCatalog {
    struct Book: Identifiable {
        let id: UUID
        let title: String
        let pages: [UUID]
        var reachable = true
    }
    var books: [Book] = []
    var trash: Set<UUID> = []
    func available(_ link: BoardLink) -> Bool {
        books.contains { $0.id == link.book && $0.reachable && $0.pages.contains(link.page) }
    }
    func label(_ link: BoardLink) -> String {
        if trash.contains(link.book) { return "Notebook in Trash" }
        guard let book = books.first(where: { $0.id == link.book }) else { return "Notebook missing" }
        guard let index = book.pages.firstIndex(of: link.page) else { return "Page missing" }
        return book.reachable ? "\(book.title) · \(index + 1)" : "Notebook unavailable"
    }
}

#if os(iOS) || BOARD_ROUTE_TEST
    extension BoardCatalog {
        init(_ shelf: SavedShelf) {
            self.init()
            guard shelf.isValid else { return }
            for row in shelf.items {
                if row.kind == .trashedNotebook { trash.insert(row.id) }
                guard row.kind == .notebook else { continue }
                books.append(
                    Book(
                        id: row.id, title: row.title, pages: row.pageIDs,
                        reachable: shelf.positions.contains { $0.notebookID == row.id && $0.reachable }))
            }
        }
    }

    extension WriterNavigation {
        // Only the advertised parked page may cross the Library boundary.
        // Revalidate the requested page inside that notebook before selecting it.
        func follow(_ link: BoardLink, visit: UUID) async -> Bool {
            guard link.valid, case .library(let shelf)? = committedLocation,
                shelf.visit == visit, BoardCatalog(shelf).available(link),
                let row = shelf.items.first(where: { $0.id == link.book }),
                let parked = shelf.positions.first(where: { $0.notebookID == link.book && $0.reachable }),
                let command = WriterCommand([
                    "op": "openNotebook", "book": link.book.uuidString,
                    "page": parked.pageID.uuidString, "visit": visit.uuidString,
                    "folder": row.parentID?.uuidString ?? "",
                    "source": "", "revision": "",
                ]),
                await navigate(command) == .selected,
                case .page(let source)? = committedLocation, source.book == link.book
            else { return false }
            if source.pageID != link.page {
                guard
                    let jump = WriterCommand([
                        "op": "openPage", "book": link.book.uuidString,
                        "page": link.page.uuidString, "visit": source.session.uuidString, "folder": "",
                        "source": source.pageID.uuidString, "revision": String(source.revision),
                    ]),
                    await navigate(jump) == .selected
                else {
                    if committedLocation == .page(source) { _ = await routes.returnToLibrary(from: source) }
                    return false
                }
            }
            guard case .page(let result)? = committedLocation else { return false }
            return result.book == link.book && result.pageID == link.page
        }
    }
#endif
