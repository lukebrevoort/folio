import Foundation

protocol StrokeArchive {
    associatedtype Stroke
    static func read(_ bytes: Data) throws -> [Stroke]
    static func write(_ strokes: [Stroke]) throws -> Data
    static func clip(_ stroke: Stroke, keeping: [CGRect]) throws -> Stroke?
    static func preservesClip(_ expected: Stroke, _ decoded: Stroke) -> Bool
    static func bounds(_ stroke: Stroke) -> CGRect
    static func translate(_ stroke: Stroke, by delta: CGSize) -> Stroke
}

extension StrokeArchive {
    static func preservesClip(_ expected: Stroke, _ decoded: Stroke) -> Bool { false }
    static func clip(_ stroke: Stroke, keeping: [CGRect]) throws -> Stroke? { throw InkEditError.refused }
}

enum InkEditError: Error { case stale, invalidGeometry, invalidArchive, refused }

/// One session for one library. Serialize operations on its existing PageStore.
final class InkEditor<Archive: StrokeArchive> {
    struct Handle: Equatable {
        let page: UUID
        let revision: UInt64
        fileprivate let generation = UUID()
    }

    enum Action {
        case select([CGPoint]), move(CGSize), cancel, pan
        case erasePath([CGPoint], halfWidth: CGFloat)
        case copy, cut, paste(CGSize), eraseStrokes, undo, redo
    }

    private struct History {
        var undo: [Data] = []
        var redo: [Data] = []
        var revision: UInt64
        var ink: Data
    }

    private let owner: PageStore
    init(store: PageStore) { owner = store }

    private var history: [UUID: History] = [:]
    private var clipboard: [Archive.Stroke] = []
    private var original = Data()
    private(set) var selected: [Int] = []
    private(set) var active: Handle?

    func open(_ id: UUID, store: isolated PageStore) throws -> Handle {
        guard owner === store else { throw InkEditError.stale }
        active = nil
        selected = []
        let page = try store.load(id)
        _ = try Self.validated(page.ink)
        // A replacement may reuse the page ID and revision. Both stacks
        // belong to the exact archive at the last successful edit.
        if let stack = history[id], stack.revision != page.revision || stack.ink != page.ink {
            history[id] = nil
        }
        original = page.ink
        return renew(id, page.revision)
    }

    private func renew(_ id: UUID, _ revision: UInt64) -> Handle {
        let handle = Handle(page: id, revision: revision)
        active = handle
        return handle
    }

    // Only final, explicitly admitted actions enter here. Preview is never persisted.
    @discardableResult
    func apply(_ action: Action, using handle: Handle, store: isolated PageStore) throws -> Handle {
        guard owner === store, handle == active else { throw InkEditError.stale }
        let prior = selected
        do {
            return try perform(action, using: handle, store: store)
        } catch InkEditError.invalidGeometry {
            // Geometry is checked before any save, clipboard or history publication.
            active = handle
            selected = prior
            throw InkEditError.invalidGeometry
        }
    }

    private func perform(_ action: Action, using handle: Handle, store: isolated PageStore) throws -> Handle {
        let id = handle.page
        // Invalidate even if the disk is unavailable or the gesture is cancelled.
        let next = renew(id, handle.revision)
        let indices = selected
        selected = []
        if case .pan = action { return next }
        if case .cancel = action { return next }

        let page = try store.load(id)
        guard page.revision == handle.revision, page.ink == original else { throw InkEditError.stale }
        var stack = history[id] ?? History(revision: page.revision, ink: original)
        let bytes: Data
        var proposedClipboard = clipboard
        switch action {
        case .undo:
            guard let prior = stack.undo.popLast() else { return next }
            stack.redo.append(original)
            bytes = prior
        case .redo:
            guard let future = stack.redo.popLast() else { return next }
            stack.undo.append(original)
            bytes = future
        default:
            guard let proposed = try Self.plan(action, original: original, indices: indices,
                                              selected: &selected, clipboard: &proposedClipboard) else {
                clipboard = proposedClipboard
                return next
            }
            bytes = proposed
            if stack.undo.count == 32 { stack.undo.removeFirst() }
            stack.undo.append(original)
            stack.redo.removeAll()
        }

        // No await between validating the snapshot and replacing the archive.
        let save = try store.prepare(page: id, ink: bytes)
        guard try store.commit(save) else { throw InkEditError.refused }
        stack.revision = save.revision
        stack.ink = bytes
        history[id] = stack
        original = bytes
        clipboard = proposedClipboard
        return renew(id, save.revision)
    }

    // Stage selection and private clipboard on copies until the owning writer succeeds.
    static func plan(_ action: Action, original: Data, indices: [Int],
                     selected: inout [Int], clipboard: inout [Archive.Stroke]) throws -> Data? {
        var strokes = try Self.validated(original)
        guard indices.allSatisfy(strokes.indices.contains) else { throw InkEditError.invalidArchive }

        let bytes: Data
        var copied: [Archive.Stroke]?
        switch action {
        case .cancel, .pan: return nil
        case let .select(points):
            guard points.count >= 3, points.allSatisfy({ Self.inWorld($0.x) && Self.inWorld($0.y) }),
                  Self.hasInterior(points) else {
                throw InkEditError.invalidGeometry
            }
            selected = strokes.indices.filter { i in
                let box = Archive.bounds(strokes[i])
                return Self.contains(CGPoint(x: box.midX, y: box.midY), polygon: points)
            }
            return nil
        case .copy:
            if !indices.isEmpty {
                clipboard = indices.map { strokes[$0] }
                selected = indices
            }
            return nil
        case .undo, .redo: throw InkEditError.refused
        case let .erasePath(points, radius):
            var eraser = try PrecisionEraser(points: points, halfWidth: radius)
            var touched = false
            strokes = try strokes.compactMap { stroke in
                guard let pieces = try eraser.remaining(in: Archive.bounds(stroke)) else { return stroke }
                touched = true
                return try Archive.clip(stroke, keeping: pieces)
            }
            guard touched else { return nil }
        case let .move(delta):
            guard !indices.isEmpty, delta != .zero else { return nil }
            for i in indices {
                // A small drag can round away at one stroke but not another.
                // Refuse the whole group before committing a partial move.
                let before = Archive.bounds(strokes[i]).origin
                strokes[i] = try Self.moved(strokes[i], delta)
                let after = Archive.bounds(strokes[i]).origin
                guard delta.width == 0 || after.x != before.x,
                      delta.height == 0 || after.y != before.y else { throw InkEditError.invalidGeometry }
            }
        case let .paste(delta):
            guard !clipboard.isEmpty else { return nil }
            strokes += try clipboard.map { try Self.moved($0, delta) }
        case .cut, .eraseStrokes:
            guard !indices.isEmpty else { return nil }
            if case .cut = action { copied = indices.map { strokes[$0] } }
            for i in indices.reversed() { strokes.remove(at: i) }
        }
        bytes = try Archive.write(strokes)
        let decoded = try Self.validated(bytes)
        guard decoded.count == strokes.count else { throw InkEditError.invalidArchive }
        if case .move = action {
            // Check the archive that will be saved, including unselected strokes.
            for i in strokes.indices where Archive.bounds(strokes[i]) != Archive.bounds(decoded[i]) {
                throw InkEditError.invalidArchive
            }
        }
        if case .erasePath = action {
            for i in strokes.indices where !Archive.preservesClip(strokes[i], decoded[i]) {
                throw InkEditError.invalidArchive
            }
        }
        guard bytes != original else { return nil }
        if let copied { clipboard = copied }
        return bytes
    }

    // Match FreeformViewport.extent without coupling this adapter to the camera.
    private static func inWorld(_ value: CGFloat) -> Bool { abs(value) <= 1_073_741_824 }

    private static func validate(_ box: CGRect) throws {
        guard box.size.width >= 0, box.size.height >= 0,
              inWorld(box.minX), inWorld(box.minY), inWorld(box.maxX), inWorld(box.maxY) else {
            throw InkEditError.invalidGeometry
        }
    }

    static func validated(_ bytes: Data) throws -> [Archive.Stroke] {
        let strokes = try Archive.read(bytes)
        for stroke in strokes { try validate(Archive.bounds(stroke)) }
        return strokes
    }

    private static func moved(_ stroke: Archive.Stroke, _ delta: CGSize) throws -> Archive.Stroke {
        guard inWorld(delta.width), inWorld(delta.height) else { throw InkEditError.invalidGeometry }
        try validate(Archive.bounds(stroke).offsetBy(dx: delta.width, dy: delta.height))
        let moved = Archive.translate(stroke, by: delta)
        try validate(Archive.bounds(moved))
        return moved
    }

    // A closed path encloses an even-odd region exactly when some part of an
    // edge is traversed an odd number of times. On each line, parity changes only
    // at endpoints. Count ends on that line together, even on opposite rays.
    // This also handles a return stroke sampled at different points.
    private static func hasInterior(_ points: [CGPoint]) -> Bool {
        var incident: [CGPoint: [CGPoint]] = [:]
        var a = points[points.count - 1]
        for b in points where a != b {
            incident[a, default: []].append(b)
            incident[b, default: []].append(a)
            a = b
        }
        for (p, var ends) in incident {
            // Every visit adds two ends. At a repeated vertex, sort the
            // undirected lines into one half-plane so equal lines pair off.
            if ends.count > 2 {
                func flip(_ q: CGPoint) -> Bool { q.y < p.y || (q.y == p.y && q.x < p.x) }
                ends.sort { u, v in
                    let turn = orientation(p, u, v)
                    return flip(u) == flip(v) ? turn > 0 : turn < 0
                }
            }
            for i in stride(from: 0, to: ends.count, by: 2) {
                if orientation(p, ends[i], ends[i + 1]) != 0 { return true }
            }
        }
        return false
    }

    // Sign of the triangle determinant. Neither an area tolerance nor rounded
    // coordinate differences can distinguish every thin loop from a line.
    private static func orientation(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Int {
        if b == c || (a.x == b.x && a.x == c.x) || (a.y == b.y && a.y == c.y) { return 0 }

        // A binary64 significand has 53 bits. Keep the common factor 2^-104
        // implicit and accumulate the six exact products in exponent order.
        var terms: [(power: Int, value: Int128)] = []
        func add(_ x: CGFloat, _ y: CGFloat, _ sign: Int128) {
            guard x != 0, y != 0 else { return }
            let product = Int128(x.significand * 0x1p52) * Int128(y.significand * 0x1p52)
            terms.append((x.exponent + y.exponent, (x.sign == y.sign ? sign : -sign) * product))
        }
        for (p, q) in [(a, b), (b, c), (c, a)] {
            add(p.x, q.y, 1)
            add(p.y, q.x, -1)
        }
        terms.sort { $0.power > $1.power }
        var total: Int128 = 0
        var power = 0
        for term in terms {
            if total != 0 {
                let shift = power - term.power
                // All remaining products together are smaller than 6 * 2^106.
                // Stop before shifting if they cannot change the sign.
                let bits = Int128.bitWidth - total.magnitude.leadingZeroBitCount
                if bits + shift > 109 { break }
                total <<= shift
            }
            total += term.value
            power = term.power
        }
        return Int(total.signum())
    }

    private static func contains(_ point: CGPoint, polygon: [CGPoint]) -> Bool {
        var inside = false
        var a = polygon[polygon.count - 1]
        for b in polygon {
            // Always evaluate from the lower end. Half-open edges skip horizontals
            // and count shared vertices once. The interpolation ratio is in [0, 1].
            let (low, high) = a.y <= b.y ? (a, b) : (b, a)
            if low.y <= point.y, point.y < high.y {
                let t = (point.y - low.y) / (high.y - low.y)
                if point.x < low.x + t * (high.x - low.x) { inside.toggle() }
            }
            a = b
        }
        return inside
    }
}
