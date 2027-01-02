import PencilKit
import AppKit

// Synthetic control points check archive fidelity, not physical Pencil response.
let tips: [PKInk.InkType] = [.pen, .pencil, .marker]
for (tip, offset) in zip(tips, [CGFloat(0), 2, 7]) {
    let widths = [CGFloat(2.1), 3.35, 6.2].map { $0 + offset }
    for width in widths {
        precondition(tip.validWidthRange.contains(width))
        precondition(abs(PKInkingTool(tip, color: .black, width: width).width - width) < 0.001)
    }
}
let samples: [CGFloat] = [0.2, 0.55, 0.9]
let strokes = tips.map { kind in
    let points = samples.enumerated().map { index, force in
        PKStrokePoint(location: CGPoint(x: 10 + index * 12, y: 20),
                      timeOffset: Double(index) / 60, size: CGSize(width: 4, height: 4),
                      opacity: 1, force: force, azimuth: 0, altitude: 1)
    }
    return PKStroke(ink: PKInk(kind, color: .black),
                    path: PKStrokePath(controlPoints: points, creationDate: Date()))
}
let bytes = PKDrawing(strokes: strokes).dataRepresentation()
let reopened = try PKDrawing(data: bytes)
precondition(reopened.strokes.map { $0.ink.inkType } == tips)
for stroke in reopened.strokes {
    precondition(stroke.path.count == samples.count)
    for (point, expected) in zip(stroke.path, samples) {
        precondition(abs(point.force - expected) < 0.01)
    }
}
print("PASS PencilKit round trip preserves three ink types and nine synthetic force samples")
