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
    private(set) var id = UUID()
    var title: String
    var revision: UInt64 = 0
    var camera = BoardCamera()
    var marks: [BoardMark] = []

    static func contains(_ p: CGPoint) -> Bool { abs(p.x) <= limit && abs(p.y) <= limit }
    var bounds: CGRect { marks.reduce(CGRect.null) { $0.union($1.bounds) } }
    func hit(_ point: CGPoint, tolerance: CGFloat) -> UUID? {
        marks.last { $0.touches(point, tolerance: tolerance) }?.id
    }

    func validate() throws {
        guard format == 1, camera.valid, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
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
    private var past = [[BoardMark]](), future = [[BoardMark]]()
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
        try candidate.validate()
        past.append(document.marks)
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
        if let marks = past.popLast() {
            future.append(document.marks)
            document.marks = marks
        }
    }
    mutating func redo() {
        cancel()
        if let marks = future.popLast() {
            past.append(document.marks)
            document.marks = marks
        }
    }
}
