import Foundation

// Synthetic strokes substitute only for PKDrawing. The selection, history,
// writer, notebook index and files are the same ones used by the product.
struct Mark: Codable, Equatable {
    let ink: String
    var box: CGRect
    // A synthetic interior hole in stroke-local coordinates.
    var notch: CGRect?

    init(_ ink: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat = 4) {
        self.ink = ink
        box = CGRect(x: x, y: y, width: width, height: 4)
    }
}

enum Marks: LassoArchive {
    static func read(_ data: Data) throws -> [Mark] {
        data.isEmpty ? [] : try JSONDecoder().decode([Mark].self, from: data)
    }

    static func write(_ strokes: [Mark]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(strokes)
    }

    static func bounds(_ stroke: Mark) -> CGRect { stroke.box }
    static func hasMask(_ stroke: Mark) -> Bool { stroke.notch != nil }
    static func sameMask(_ lhs: Mark, _ rhs: Mark) -> Bool { lhs.notch == rhs.notch }

    static func scaled(_ stroke: Mark, around anchor: CGPoint, factor: CGFloat) -> Mark {
        var result = stroke
        result.box = CGRect(x: anchor.x + (stroke.box.minX - anchor.x) * factor,
                            y: anchor.y + (stroke.box.minY - anchor.y) * factor,
                            width: stroke.box.width * factor, height: stroke.box.height * factor)
        return result
    }

    static func translated(_ stroke: Mark, by delta: CGSize) -> Mark {
        var result = stroke
        result.box = stroke.box.offsetBy(dx: delta.width, dy: delta.height)
        return result
    }
}
