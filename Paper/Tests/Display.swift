import Foundation

// Linux only. Record exactly the production PaperPattern.draw operations.
// The browser's 2D canvas is the display double for these local view points.
struct CGColor {
    let gray, alpha: CGFloat
}
final class CGContext {
    var lines = [[Double]](), dots = [[Double]](), clipBox = [Double]()
    var width = 0.0
    var color: CGColor?
    var start: CGPoint?
    func saveGState() {}
    func restoreGState() {}
    func beginPath() {}
    func strokePath() {}
    func setStrokeColor(_ value: CGColor) { color = value }
    func setFillColor(_ value: CGColor) { color = value }
    func setLineWidth(_ value: CGFloat) { width = Double(value) }
    func clip(to rect: CGRect) { clipBox = box(rect) }
    func move(to point: CGPoint) { start = point }
    func addLine(to point: CGPoint) {
        lines.append([Double(start!.x), Double(start!.y), Double(point.x), Double(point.y)])
    }
    func fillEllipse(in rect: CGRect) { dots.append(box(rect)) }
    func box(_ rect: CGRect) -> [Double] {
        [rect.minX, rect.minY, rect.width, rect.height].map(Double.init)
    }
}

@MainActor
enum TestPattern {
    static func update(_ host: UIView?, _ request: Message) -> Message? {
        guard request["fixture"] as? String == "paperFrame" else { return nil }
        guard let host, let canvas = host.subviews.last as? PKCanvasView else { return [:] }
        let backgrounds = host.subviews.compactMap { $0 as? NotebookUnderlay }
        if host.subviews.contains(where: { $0 is PDFPaper }) {
            precondition(backgrounds.isEmpty)
            return ["fixed": true]
        }
        guard let sheet = backgrounds.first else { return [:] }
        precondition(backgrounds.count == 1 && host.subviews.first === sheet)
        precondition(!sheet.isUserInteractionEnabled && !sheet.isOpaque && !canvas.isOpaque)
        if let w = request["width"] as? Double, let h = request["height"] as? Double {
            host.bounds.size = CGSize(width: w, height: h)
            canvas.bounds.size = host.bounds.size // UIKit flexible width/height
            host.layoutSubviews()
        }
        if let scale = request["scale"] as? Double, let x = request["x"] as? Double, let y = request["y"] as? Double {
            canvas.setZoomScale(scale, animated: false)
            canvas.setContentOffset(CGPoint(x: x, y: y), animated: false)
            host.layoutSubviews()
        }
        guard let pattern = sheet.pattern(), let style = sheet.selection?.style.rawValue else { return [:] }
        let context = CGContext()
        pattern.draw(in: context, dark: request["dark"] as? Bool == true)
        let zoom = canvas.zoomScale, offset = canvas.contentOffset
        let ink = canvas.drawing.strokes.map { mark -> [Double] in
            let rect = mark.box
            return [Double(mark.ink)!, Double(rect.minX * zoom - offset.x), Double(rect.minY * zoom - offset.y),
                    Double(rect.width * zoom), Double(rect.height * zoom)]
        }
        return ["style": style, "clip": context.clipBox, "width": context.width,
                "gray": Double(context.color!.gray), "alpha": Double(context.color!.alpha),
                "lines": context.lines, "dots": context.dots, "ink": ink,
                "scale": Double(zoom), "offset": [Double(offset.x), Double(offset.y)]]
    }
}
