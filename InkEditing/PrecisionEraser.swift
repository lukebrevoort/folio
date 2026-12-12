import Foundation

/// A final gesture is the union of its square samples, in page coordinates.
/// Never bridge missing samples by connecting the first point to the last.
struct PrecisionEraser {
    // Keep opposing edges through every cut. Rebuilding the far side from
    // origin + size can turn a decimal tangent into a positive-area mask.
    private struct Edges {
        let minX, minY, maxX, maxY: CGFloat

        init(_ left: CGFloat, _ top: CGFloat, _ right: CGFloat, _ bottom: CGFloat) {
            minX = left
            minY = top
            maxX = right
            maxY = bottom
        }

        var rect: CGRect { CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY) }
    }

    private let centers: [CGPoint]
    private let radius: CGFloat
    private var budget = 65_536

    init(points: [CGPoint], halfWidth r: CGFloat) throws {
        guard (1...128).contains(points.count), (0.5...32).contains(r) else {
            throw InkEditError.invalidGeometry
        }
        let extent: CGFloat = 1_073_741_824
        var samples: [CGPoint] = []
        var previous: CGPoint?
        for point in points {
            guard abs(point.x) <= extent - r, abs(point.y) <= extent - r else {
                throw InkEditError.invalidGeometry
            }
            if let previous {
                guard abs(point.x - previous.x) <= r, abs(point.y - previous.y) <= r else {
                    throw InkEditError.invalidGeometry
                }
                if point == previous { continue }
            }
            samples.append(point)
            previous = point
        }
        centers = samples
        radius = r
    }

    // At a tangent the center, edge and radius may each have rounded in
    // opposite directions. Allow half a local spacing per input and one
    // half for the distance subtraction. Never shrink a resolved cut.
    private func overlaps(_ center: CGFloat, _ low: CGFloat, _ high: CGFloat) -> Bool {
        if low <= center && center <= high { return true }
        let edge = center < low ? low : high
        let distance = abs(center - edge)
        let uncertainty = (center.ulp + edge.ulp + radius.ulp + distance.ulp) / 2
        return radius - distance > uncertainty
    }

    /// Nil means no contact. An empty array means the entire bounds were covered.
    mutating func remaining(in bounds: CGRect) throws -> [CGRect]? {
        guard bounds.size.width > 0, bounds.size.height > 0,
              bounds.maxX > bounds.minX, bounds.maxY > bounds.minY,
              [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy({ abs($0) <= 1_073_741_824 }) else {
            throw InkEditError.invalidGeometry
        }
        var pieces = [Edges(bounds.minX, bounds.minY, bounds.maxX, bounds.maxY)]
        var hit = false
        for center in centers {
            if pieces.isEmpty { break }
            budget -= pieces.count
            guard budget >= 0 else { throw InkEditError.invalidGeometry }
            var next: [Edges] = []
            for box in pieces {
                let cut = Edges(max(box.minX, center.x - radius), max(box.minY, center.y - radius),
                                min(box.maxX, center.x + radius), min(box.maxY, center.y + radius))
                guard cut.minX < cut.maxX, cut.minY < cut.maxY,
                      overlaps(center.x, box.minX, box.maxX),
                      overlaps(center.y, box.minY, box.maxY) else {
                    next.append(box)
                    continue
                }
                hit = true
                // Disjoint interiors: full-width top/bottom, sides only beside the cut.
                func keep(_ left: CGFloat, _ top: CGFloat, _ right: CGFloat, _ bottom: CGFloat) {
                    if left < right && top < bottom {
                        next.append(Edges(left, top, right, bottom))
                    }
                }
                keep(box.minX, box.minY, box.maxX, cut.minY)
                keep(box.minX, cut.maxY, box.maxX, box.maxY)
                keep(box.minX, cut.minY, cut.minX, cut.maxY)
                keep(cut.maxX, cut.minY, box.maxX, cut.maxY)
            }
            guard next.count <= 256 else { throw InkEditError.invalidGeometry }
            pieces = next
        }
        return hit ? pieces.map(\.rect) : nil
    }
}
