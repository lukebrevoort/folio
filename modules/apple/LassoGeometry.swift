import Foundation

// Page-space, even-odd, whole-stroke geometry from the public InkEditor (#116).
// Pointer samples arrive in local view points. Nothing is inferred from a title,
// a stroke count or the screen's global origin.
enum LassoGeometry {
    static func valid(_ point: CGPoint) -> Bool {
        abs(point.x) <= 1_073_741_824 && abs(point.y) <= 1_073_741_824
    }

    static func valid(_ r: CGRect) -> Bool {
        r.size.width >= 0 && r.size.height >= 0 && valid(r.origin) && valid(CGPoint(x: r.maxX, y: r.maxY))
    }

    static func parse(_ path: String, _ viewport: LassoViewport) throws -> (paper: [CGPoint], enclosesOnScreen: Bool) {
        guard !path.isEmpty, path.utf8.count <= 65_536 else { throw LassoError.invalidPath }
        let pairs = path.split(separator: " ", omittingEmptySubsequences: false)
        guard pairs.count <= 1024 else { throw LassoError.invalidPath }
        var samples = [CGPoint]()
        let points = try pairs.map { pair in
            let xy = pair.split(separator: ",", omittingEmptySubsequences: false)
            guard xy.count == 2, let x = Double(xy[0]), let y = Double(xy[1]) else {
                throw LassoError.invalidPath
            }
            let sample = CGPoint(x: x, y: y)
            let point = try viewport.point(sample)
            if pairs.count >= 3 { samples.append(sample) }
            return point
        }
        // Fractional zoom can round a retraced line into a tiny polygon.
        // Classify in the original view only after every point passed validation.
        return (points, !samples.isEmpty && hasInterior(samples))
    }

    // A closed path encloses an even-odd region exactly when some part of an
    // edge is traversed an odd number of times. On each line, parity changes only
    // at endpoints. Count ends on that line together, even on opposite rays.
    // This also handles a return stroke sampled at different points.
    static func hasInterior(_ points: [CGPoint]) -> Bool {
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

    // Same exact determinant as #116. Int64's two-word product keeps the
    // 106-bit mantissa available on iOS 17 too, without requiring Int128.
    private static func orientation(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Int {
        if b == c || (a.x == b.x && a.x == c.x) || (a.y == b.y && a.y == c.y) { return 0 }
        var terms: [(power: Int, high: Int64, low: UInt64)] = []
        func add(_ x: CGFloat, _ y: CGFloat, _ sign: Int64) {
            guard x != 0, y != 0 else { return }
            let m = Int64(x.significand * 0x1p52) * (x.sign == y.sign ? sign : -sign)
            let value = m.multipliedFullWidth(by: Int64(y.significand * 0x1p52))
            terms.append((x.exponent + y.exponent, value.high, value.low))
        }
        for (p, q) in [(a,b), (b,c), (c,a)] {
            add(p.x, q.y, 1)
            add(p.y, q.x, -1)
        }
        var high: Int64 = 0, low: UInt64 = 0
        var power = 0
        for term in terms.sorted(by: { $0.power > $1.power }) {
            if high != 0 || low != 0 {
                let shift = power - term.power
                let hi = high < 0 ? ~high + (low == 0 ? 1 : 0) : high
                let lo = high < 0 ? 0 &- low : low
                let bits = hi != 0 ? 128 - hi.leadingZeroBitCount : 64 - lo.leadingZeroBitCount
                // The remaining six products together cannot reverse this sign.
                if bits + shift > 109 { break }
                high = (high << shift) | Int64(bitPattern: low >> (64 - shift))
                low <<= shift
            }
            let sum = low.addingReportingOverflow(term.low)
            high += term.high + (sum.overflow ? 1 : 0)
            low = sum.partialValue
            power = term.power
        }
        return high < 0 ? -1 : (high == 0 && low == 0 ? 0 : 1)
    }

    static func contains(_ point: CGPoint, polygon: [CGPoint]) -> Bool {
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
