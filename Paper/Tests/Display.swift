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

// Read only a currently presented, writer-validated drag. Never derive a
// selection from the outline, mutate the drawing or keep a second ticket.
private extension InkSurface {
    func displayDrag(_ sample: String?) -> PencilLasso.Drag? {
        guard let sample, let preview, let canvas, let viewport = lassoViewport,
              let drag = module.drag(sample, on: self, canvas: canvas, viewport: viewport),
              drag.ticket == preview.ticket else { return nil }
        return drag
    }
}

@MainActor
enum TestPattern {
    static func update(_ host: UIView?, _ request: Message, sample: String?) -> Message? {
        guard request["fixture"] as? String == "paperFrame" else { return nil }
        guard let host, let canvas = host.subviews.last as? PKCanvasView else { return [:] }
        let backgrounds = host.subviews.compactMap { $0 as? NotebookUnderlay }
        if let pdf = host.subviews.first(where: { $0 is PDFPaper }) as? PDFPaper {
            precondition(backgrounds.isEmpty)
            // Preserve the existing background probe. In the browser show
            // only the overlay on the actual visible sheet, never fake a PDF.
            guard let w = request["width"] as? Double, let h = request["height"] as? Double else {
                return ["fixed": true]
            }
            let size = CGSize(width: w, height: h)
            if host.bounds.size != size {
                host.bounds.size = size
                host.layoutSubviews()
                pdf.draw(pdf.bounds)
            }
            guard let area = pdf.area else { return [:] }
            return ["fixed": true, "clip": CGContext().box(area),
                    "ink": ink(host, canvas, sample), "scale": Double(canvas.zoomScale)]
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
        return ["style": style, "clip": context.clipBox, "width": context.width,
                "gray": Double(context.color!.gray), "alpha": Double(context.color!.alpha),
                "lines": context.lines, "dots": context.dots, "ink": ink(host, canvas, sample),
                "scale": Double(canvas.zoomScale), "offset": [Double(canvas.contentOffset.x), Double(canvas.contentOffset.y)]]
    }

    private static func ink(_ host: UIView, _ canvas: PKCanvasView, _ sample: String?) -> [[Double]] {
        let drag = (host as? InkSurface)?.displayDrag(sample)
        let selected = Set(drag?.indices ?? [])
        let zoom = canvas.zoomScale, offset = canvas.contentOffset
        var fixed = [[Double]](), lifted = [[Double]]()
        for (index, mark) in canvas.drawing.strokes.enumerated() {
            let rect = mark.box
            let moving = selected.contains(index)
            // The validated offset is already in view points, even at fractional zoom.
            let delta = moving ? (drag?.offset ?? .zero) : .zero
            let row = [Double(mark.ink)!, Double(rect.minX * zoom - offset.x + delta.width),
                       Double(rect.minY * zoom - offset.y + delta.height),
                       Double(rect.width * zoom), Double(rect.height * zoom)]
            if moving { lifted.append(row) } else { fixed.append(row) }
        }
        return fixed + lifted
    }
}
