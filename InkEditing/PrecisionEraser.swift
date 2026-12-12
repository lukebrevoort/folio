import Foundation

/// A final gesture is the union of its square samples, in page coordinates.
/// Never bridge missing samples by connecting the first point to the last.
struct PrecisionEraser {
    private let dabs: [CGRect]
    private var budget = 65_536

    init(points: [CGPoint], halfWidth r: CGFloat) throws {
        guard (1...128).contains(points.count), (0.5...32).contains(r) else {
            throw InkEditError.invalidGeometry
        }
        let extent: CGFloat = 1_073_741_824
        var boxes: [CGRect] = []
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
            boxes.append(CGRect(x: point.x - r, y: point.y - r, width: 2 * r, height: 2 * r))
            previous = point
        }
        dabs = boxes
    }

    /// Nil means no contact. An empty array means the entire bounds were covered.
    mutating func remaining(in bounds: CGRect) throws -> [CGRect]? {
        guard bounds.size.width > 0, bounds.size.height > 0,
              bounds.maxX > bounds.minX, bounds.maxY > bounds.minY,
              [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].allSatisfy({ abs($0) <= 1_073_741_824 }) else {
            throw InkEditError.invalidGeometry
        }
        var pieces = [bounds]
        var hit = false
        for dab in dabs {
            if pieces.isEmpty { break }
            budget -= pieces.count
            guard budget >= 0 else { throw InkEditError.invalidGeometry }
            var next: [CGRect] = []
            for box in pieces {
                let cut = box.intersection(dab)
                guard !cut.isNull, cut.width > 0, cut.height > 0 else {
                    next.append(box)
                    continue
                }
                hit = true
                // Disjoint interiors: full-width top/bottom, sides only beside the cut.
                func keep(_ left: CGFloat, _ top: CGFloat, _ right: CGFloat, _ bottom: CGFloat) {
                    if left < right && top < bottom {
                        next.append(CGRect(x: left, y: top, width: right - left, height: bottom - top))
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
        return hit ? pieces : nil
    }
}
