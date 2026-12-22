import Foundation

/// Geometry in local view points. Use the canvas transform unchanged, even mid-pan.
struct PaperPattern {
    enum Mark: Equatable {
        case line(CGPoint, CGPoint)
        case dot(CGPoint)
    }

    let clip: CGRect
    let scale: CGFloat
    let marks: [Mark]

    init?(style: PaperStyle, frame: PaperViewport.Frame) {
        let size = frame.paper
        guard [size.width, size.height, frame.size.width, frame.size.height].allSatisfy({
            $0.isFinite && $0 > 0 && $0 <= 8192
        }), frame.scale.isFinite, frame.scale > 0, frame.scale <= 64,
            frame.offset.x.isFinite, frame.offset.y.isFinite else { return nil }
        scale = frame.scale
        let end = frame.viewPoint(CGPoint(x: size.width, y: size.height))
        let sheet = CGRect(origin: frame.viewPoint(.zero),
                           size: CGSize(width: size.width * scale, height: size.height * scale))
        clip = sheet.intersection(CGRect(origin: .zero, size: frame.size))
        guard !clip.isEmpty else { return nil }
        let step: CGFloat = 28
        let xs = stride(from: step, to: size.width, by: step).map { frame.viewPoint(CGPoint(x: $0, y: 0)).x }
        let ys = stride(from: step, to: size.height, by: step).map { frame.viewPoint(CGPoint(x: 0, y: $0)).y }
        var result: [Mark] = []
        if style == .ruled || style == .grid {
            for y in ys { result.append(.line(CGPoint(x: sheet.minX, y: y), CGPoint(x: end.x, y: y))) }
        }
        if style == .grid {
            for x in xs { result.append(.line(CGPoint(x: x, y: sheet.minY), CGPoint(x: x, y: end.y))) }
        }
        if style == .dot {
            let visible = clip.insetBy(dx: -scale, dy: -scale)
            for y in ys where visible.minY <= y && y <= visible.maxY {
                for x in xs where visible.minX <= x && x <= visible.maxX {
                    result.append(.dot(CGPoint(x: x, y: y)))
                }
            }
        }
        marks = result
    }
}

#if canImport(CoreGraphics)
import CoreGraphics

extension PaperPattern {
    func draw(in context: CGContext, dark: Bool) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: clip)
        let color = CGColor(gray: dark ? 1 : 0, alpha: dark ? 0.32 : 0.24)
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(0.7 * scale)
        context.beginPath()
        for mark in marks {
            switch mark {
            case let .line(a, b):
                context.move(to: a)
                context.addLine(to: b)
            case let .dot(p):
                context.fillEllipse(in: CGRect(x: p.x - scale, y: p.y - scale, width: 2 * scale, height: 2 * scale))
            }
        }
        context.strokePath()
    }
}
#endif
