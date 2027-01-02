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
    var group: UUID?
    enum Nib: String, Codable, CaseIterable { case pen, pencil, marker }
    struct Style: Codable, Equatable {
        var nib: Nib = .pen
        var size: CGFloat = 3.35
        var rgb: UInt32 = 0x23272c
        var width: CGFloat { size + (nib == .marker ? 7 : nib == .pencil ? 2 : 0) }
        var valid: Bool { (1...10).contains(size) && rgb <= 0xffffff }
    }
    var style: Style?
    var width: CGFloat { style?.width ?? 3 }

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
        format = max(2, format)
        links = value
    }
    fileprivate mutating func insert(_ object: BoardObject, at center: CGPoint) {
        format = max(3, format)
        if links == nil { links = [] }
        let group = UUID()
        marks += object.preview(at: center).map {
            BoardMark(points: $0.points, color: $0.color, group: group, style: $0.style)
        }
    }
    fileprivate mutating func protectStyle() {
        if marks.contains(where: { $0.style != nil }) {
            format = 4
            if links == nil { links = [] }
        }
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
        guard (format == 1 && links == nil) || ((2...4).contains(format) && links != nil),
            marks.allSatisfy({ $0.style == nil || (format == 4 && $0.style?.valid == true) }),
            format >= 3 || !marks.contains(where: { $0.group != nil }),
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
    private var drag: [(index: Int, source: BoardMark)]?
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
    private mutating func record(_ snapshot: BoardDocument) throws {
        var candidate = snapshot
        candidate.protectStyle()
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
        guard let hit = document.marks.first(where: { $0.id == id }) else { return }
        drag = document.marks.enumerated().compactMap { i, mark in
            mark.id == id || (hit.group != nil && mark.group == hit.group) ? (i, mark) : nil
        }
    }
    mutating func previewMove(_ delta: CGPoint) {
        guard let drag else { return }
        for item in drag { document.marks[item.index] = item.source.translated(by: delta) }
    }
    mutating func cancel() {
        if let drag { for item in drag { document.marks[item.index] = item.source } }
        drag = nil
    }
    mutating func finishMove() throws {
        guard drag != nil else { return }
        let moved = document.marks
        cancel()
        if moved != document.marks { try commit(moved) }
    }
    mutating func place(_ object: BoardObject, at center: CGPoint) throws {
        try object.validate()
        guard drag == nil && BoardDocument.contains(center) else { throw BoardFault.invalid }
        var candidate = document
        candidate.insert(object, at: center)
        try record(candidate)
    }
    private mutating func restore(_ prior: BoardDocument) {
        var restored = prior
        restored.revision = document.revision
        restored.camera = document.camera
        document = restored
    }
    mutating func undo() {
        cancel()
        if let prior = past.popLast() {
            future.append(document)
            restore(prior)
        }
    }
    mutating func redo() {
        cancel()
        if let prior = future.popLast() {
            past.append(document)
            restore(prior)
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

/// Session-only tools. Persist exactly the same point arrays as ordinary Board ink.
struct BoardPrecision: Equatable {
    enum Mode { case freehand, line, adjust }
    var mode: Mode = .freehand
    var snap = false

    mutating func disable() { self = Self() }

    // A canceled or resized view cannot reinterpret the old contact as a new stroke.
    struct Contact {
        let camera: BoardCamera
        let size: CGSize
        let tool: BoardPrecision
        func admits(_ current: BoardPrecision, _ view: BoardCamera, _ extent: CGSize) -> Bool {
            current == tool && camera == view && size == extent
        }
    }

    func preview(_ samples: [CGPoint], color: BoardMark.Color, scale: CGFloat, marks: [BoardMark])
        -> BoardMark?
    {
        guard let start = samples.first, let end = samples.last else { return nil }
        if mode == .freehand { return BoardMark(points: samples, color: color) }
        guard scale.isFinite, scale > 0, end.x.isFinite, end.y.isFinite,
            hypot(end.x - start.x, end.y - start.y) * scale >= 4
        else { return nil }
        var line = BoardMark(points: [start, end], color: color)
        var moving = 1
        var aim = end
        if mode == .adjust {
            var best: CGFloat = 16
            var selected: BoardMark?
            // Prefer the nearest handle in display points, with topmost winning ties.
            for candidate in marks.reversed() where candidate.isSegment {
                for (i, p) in candidate.points.enumerated() {
                    let distance = hypot(start.x - p.x, start.y - p.y) * scale
                    guard distance < best else { continue }
                    best = distance
                    selected = candidate
                    moving = i
                }
            }
            guard let selected else { return nil }
            line = selected
            let p = selected.points[moving]
            aim = CGPoint(x: p.x + (end.x - start.x), y: p.y + (end.y - start.y))
        }
        let fixed = line.points[1 - moving]
        guard BoardDocument.contains(fixed) else { return nil }
        var dx = aim.x - fixed.x
        var dy = aim.y - fixed.y
        let length = hypot(dx, dy)
        guard length.isFinite, length > 0 else { return nil }
        if snap {
            let step = CGFloat.pi / 12
            let angle = (atan2(dy, dx) / step).rounded() * step
            let x = cos(angle)
            let y = sin(angle)
            dx = abs(x) < 1e-12 ? 0 : x * length
            dy = abs(y) < 1e-12 ? 0 : y * length
        }
        // Intersect the ray with the world boundary. Independent axis clamps would bend the angle.
        let limit = BoardDocument.limit
        func fraction(_ p: CGFloat, _ delta: CGFloat) -> CGFloat {
            if delta == 0 { return 1 }
            return ((delta > 0 ? limit : -limit) - p) / delta
        }
        let t = min(1, fraction(fixed.x, dx), fraction(fixed.y, dy))
        guard length * t * scale >= 4 else { return nil }
        line.points[moving] = CGPoint(
            x: max(-limit, min(limit, fixed.x + t * dx)),
            y: max(-limit, min(limit, fixed.y + t * dy)))
        return line
    }
}

extension BoardMark {
    var isSegment: Bool { points.count == 2 && points[0] != points[1] }
}

extension BoardEditor {
    mutating func applyStroke(_ mark: BoardMark) throws {
        guard let index = document.marks.firstIndex(where: { $0.id == mark.id }) else {
            try append(mark)
            return
        }
        let old = document.marks[index]
        guard old.isSegment && mark.isSegment && old.color == mark.color, old.group == mark.group, old.style == mark.style,
            old.points[0] == mark.points[0] || old.points[1] == mark.points[1]
        else { throw BoardFault.invalid }
        guard old != mark else { return }
        var next = document.marks
        next[index] = mark
        try commit(next)
    }
}

// All tool changes, including Locate and Link page, leave precision together.
struct BoardInput {
    enum Tool: String, CaseIterable {
        case pan = "Pan"
        case draw = "Pen"
        case erase = "Eraser"
        case lasso = "Lasso"
    }

    var tool: Tool = .draw {
        didSet { if tool != .draw { precision.disable() } }
    }
    var precision = BoardPrecision()

    mutating func choose(_ mode: BoardPrecision.Mode) {
        tool = .draw
        if mode == .freehand { precision.disable() } else { precision.mode = mode }
    }
}

/// A reusable vector snapshot has its own identity and no page, card or Board references.
struct BoardObject: Codable, Identifiable, Equatable {
    private(set) var id = UUID()
    private var version = 1
    let title: String
    let marks: [BoardMark]
    var bounds: CGRect { marks.reduce(CGRect.null) { $0.union($1.bounds) } }

    init(capturing board: BoardDocument, in frame: CGRect, title: String) throws {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        // A clipped group cannot silently become a different symbol.
        let selected = board.marks.filter { frame.contains($0.bounds) }
        let groups = Set(selected.compactMap(\.group))
        guard
            !board.marks.contains(where: { mark in
                guard let group = mark.group else { return false }
                return groups.contains(group) && !frame.contains(mark.bounds)
            })
        else { throw BoardFault.invalid }
        marks = selected.map { BoardMark(points: $0.points, color: $0.color, style: $0.style) }
        if marks.contains(where: { $0.style != nil }) { version = 2 }
        try validate()
    }

    func validate() throws {
        guard version == (marks.contains(where: { $0.style != nil }) ? 2 : 1), !title.isEmpty, title.count <= 60, title.utf8.count <= 256,
            !marks.isEmpty, marks.count <= 256, marks.reduce(0, { $0 + $1.points.count }) <= 12000,
            marks.allSatisfy({ $0.group == nil })
        else { throw BoardFault.invalid }
        var check = BoardDocument(title: title)
        check.marks = marks
        check.protectStyle()
        try check.validate()
    }

    func preview(at center: CGPoint) -> [BoardMark] {
        let box = bounds
        let delta = CGPoint(x: center.x - box.midX, y: center.y - box.midY)
        return marks.map { $0.translated(by: delta) }
    }
}

extension BoardDocument {
    // Reusable objects remain indivisible, including during erasure.
    func expanded(_ ids: Set<UUID>) -> Set<UUID> {
        let groups = Set(marks.compactMap { ids.contains($0.id) ? $0.group : nil })
        return ids.union(marks.compactMap { mark in
            guard let group = mark.group, groups.contains(group) else { return nil }
            return mark.id
        })
    }

    func enclosed(by path: [CGPoint]) -> Set<UUID> {
        guard path.count >= 3, let last = path.last else { return [] }
        func inside(_ p: CGPoint) -> Bool {
            var hit = false
            var a = last
            for b in path {
                if (a.y > p.y) != (b.y > p.y),
                    p.x < a.x + (p.y - a.y) * (b.x - a.x) / (b.y - a.y)
                { hit.toggle() }
                a = b
            }
            return hit
        }
        return expanded(Set(marks.filter { $0.points.allSatisfy(inside) }.map(\.id)))
    }

    // Sweep each input segment, including gaps between fast touch samples.
    func erased(from a: CGPoint, to b: CGPoint, radius: CGFloat) -> Set<UUID> {
        let sweep = BoardMark(points: [a, b], color: .ink)
        func side(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat {
            (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
        }
        let area = sweep.bounds.insetBy(dx: -radius, dy: -radius)
        return expanded(Set(marks.filter { mark in
            guard area.intersects(mark.bounds) else { return false }
            if mark.touches(a, tolerance: radius) || mark.touches(b, tolerance: radius) { return true }
            var previous = mark.points[0]
            for point in mark.points {
                if sweep.touches(point, tolerance: radius + (mark.width - sweep.width) / 2)
                    || (side(a,b,previous) * side(a,b,point) < 0
                        && side(previous,point,a) * side(previous,point,b) < 0) { return true }
                previous = point
            }
            return false
        }.map(\.id)))
    }

    func transformed(_ ids: Set<UUID>, from start: CGPoint, to end: CGPoint, anchor: CGPoint?) -> [BoardMark] {
        let delta = CGPoint(x: end.x - start.x, y: end.y - start.y)
        let changed = marks.map { mark in
            guard ids.contains(mark.id) else { return mark }
            guard let anchor else { return mark.translated(by: delta) }
            let x = start.x - anchor.x, y = start.y - anchor.y
            guard x*x + y*y > 0 else { return mark }
            let scale = min(8, max(0.125, 1 + (delta.x*x + delta.y*y) / (x*x + y*y)))
            var result = mark
            result.points = mark.points.map {
                CGPoint(x: anchor.x + ($0.x - anchor.x) * scale, y: anchor.y + ($0.y - anchor.y) * scale)
            }
            return result
        }
        guard let anchor else { return changed }
        // The Board keeps stroke widths in world units. Re-align the outer
        // ink edge as one group, including when different nibs define each edge.
        func envelope(_ list: [BoardMark]) -> CGRect {
            list.reduce(CGRect.null) { ids.contains($1.id) ? $0.union($1.bounds) : $0 }
        }
        let before = envelope(marks), after = envelope(changed)
        guard !before.isNull, !after.isNull else { return changed }
        let shift = CGPoint(
            x: anchor.x == before.minX ? anchor.x - after.minX : anchor.x == before.maxX ? anchor.x - after.maxX : 0,
            y: anchor.y == before.minY ? anchor.y - after.minY : anchor.y == before.maxY ? anchor.y - after.maxY : 0)
        guard shift != .zero else { return changed }
        return changed.map { ids.contains($0.id) ? $0.translated(by: shift) : $0 }
    }
}

extension BoardEditor {
    mutating func editSelection(_ ids: Set<UUID>, from a: CGPoint, to b: CGPoint, anchor: CGPoint? = nil,
                                erase: Bool = false) throws {
        guard !ids.isEmpty, document.expanded(ids) == ids,
            ids.isSubset(of: Set(document.marks.map(\.id))) else { throw BoardFault.invalid }
        let next = erase ? document.marks.filter { !ids.contains($0.id) }
            : document.transformed(ids, from: a, to: b, anchor: anchor)
        if next != document.marks { try commit(next) }
    }
}
