#if canImport(PencilKit)
import Foundation
import PencilKit
#if os(iOS)
import UIKit
#endif

enum PencilArchive: StrokeArchive {
    static func read(_ bytes: Data) throws -> [PKStroke] {
        if bytes.isEmpty { return [] }
        return try PKDrawing(data: bytes).strokes
    }

    static func write(_ strokes: [PKStroke]) -> Data {
        PKDrawing(strokes: strokes).dataRepresentation()
    }

    static func bounds(_ stroke: PKStroke) -> CGRect { stroke.renderBounds }

    #if os(iOS)
    static func clip(_ stroke: PKStroke, keeping pieces: [CGRect]) throws -> PKStroke? {
        // A PencilKit mask lives before the stroke transform. Never reinterpret
        // page coordinates in another space or replace an existing mask.
        guard stroke.mask == nil, stroke.transform.isIdentity else { throw InkEditError.refused }
        for point in stroke.path {
            guard point.location.x.isFinite, point.location.y.isFinite,
                  point.size.width.isFinite, point.size.width > 0,
                  point.size.height.isFinite, point.size.height > 0,
                  point.force.isFinite, point.timeOffset.isFinite,
                  point.azimuth.isFinite, point.altitude.isFinite, point.opacity.isFinite else {
                throw InkEditError.invalidGeometry
            }
        }
        guard !pieces.isEmpty else { return nil }
        let mask = UIBezierPath()
        for piece in pieces { mask.append(UIBezierPath(rect: piece)) }
        var result = stroke
        result.mask = mask
        guard result.mask?.cgPath == mask.cgPath else { throw InkEditError.invalidArchive }
        return result
    }

    // Reject even a visually equivalent re-encoding if we cannot verify the mask.
    static func preservesClip(_ a: PKStroke, _ b: PKStroke) -> Bool {
        guard a.mask?.cgPath == b.mask?.cgPath, a.transform == b.transform,
              a.ink.inkType == b.ink.inkType, a.ink.color.isEqual(b.ink.color),
              a.path.count == b.path.count else { return false }
        return zip(a.path, b.path).allSatisfy { lhs, rhs in
            lhs.location == rhs.location && lhs.size == rhs.size && lhs.force == rhs.force &&
                lhs.timeOffset == rhs.timeOffset && lhs.opacity == rhs.opacity &&
                lhs.altitude == rhs.altitude && lhs.azimuth == rhs.azimuth
        }
    }
    #endif

    static func translate(_ stroke: PKStroke, by delta: CGSize) -> PKStroke {
        var copy = stroke
        copy.transform = stroke.transform.concatenating(
            CGAffineTransform(translationX: delta.width, y: delta.height))
        return copy
    }
}
#endif
