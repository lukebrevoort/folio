#if canImport(PencilKit)
import Foundation
import PencilKit

enum PencilArchive: StrokeArchive {
    static func read(_ bytes: Data) throws -> [PKStroke] {
        if bytes.isEmpty { return [] }
        return try PKDrawing(data: bytes).strokes
    }

    static func write(_ strokes: [PKStroke]) -> Data {
        PKDrawing(strokes: strokes).dataRepresentation()
    }

    static func bounds(_ stroke: PKStroke) -> CGRect { stroke.renderBounds }

    static func translate(_ stroke: PKStroke, by delta: CGSize) -> PKStroke {
        var copy = stroke
        copy.transform = stroke.transform.concatenating(
            CGAffineTransform(translationX: delta.width, y: delta.height))
        return copy
    }
}
#endif
