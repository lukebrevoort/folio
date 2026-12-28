import Foundation

// Supply the UIKit values that the production PDFPaper reads. No pixels,
// application routing, selection math, transforms or gestures are faked here.
struct UIEdgeInsets: Equatable {
    let top, left, bottom, right: CGFloat
}

@MainActor
class LinuxView {
    enum Mode { case redraw }
    enum Insets { case never }
    var mask: UIView?
    var isOpaque = true, contentMode = Mode.redraw
    var contentInsetAdjustmentBehavior = Insets.never
    var bounces = true, bouncesZoom = true
    var showsHorizontalScrollIndicator = true, showsVerticalScrollIndicator = true
    var minimumZoomScale: CGFloat = 1, maximumZoomScale: CGFloat = 1
    var contentInset = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    func draw(_ rect: CGRect) {}
    func setNeedsDisplay() {}
    func point(inside point: CGPoint, with event: UIEvent?) -> Bool { true }
}

extension UIView {
    var frame: CGRect {
        get { bounds }
        set { bounds.size = newValue.size }
    }
}

extension UIScrollView {
    func setZoomScale(_ value: CGFloat, animated: Bool) { zoomScale = value }
    func setContentOffset(_ value: CGPoint, animated: Bool) {
        contentOffset = value
        bounds.origin = value
    }
}

struct LinuxContext {}
func UIGraphicsGetCurrentContext() -> LinuxContext? { LinuxContext() }

@MainActor
final class PDFKitRenderer {
    let underlay: PDFUnderlay
    static var refuse = false
    init(_ book: PDFNotebook) { underlay = PDFUnderlay(book) }
    func draw(_ placement: PDFUnderlay.Placement, live: PaperViewport, in context: LinuxContext) throws {
        guard !Self.refuse, underlay.accepts(placement, live: live) else { throw PDFImportError.mismatch }
    }
}

@MainActor
enum TestDisplay {
    static func update(_ view: UIView?, _ request: [String: Any]) async -> [String: Any]? {
        let render = request["fixture"] as? String == "render"
        guard render || request["op"] as? String == "state", let view,
              let paper = view.subviews.compactMap({ $0 as? PDFPaper }).first,
              let canvas = view.subviews.last as? PKCanvasView else { return nil }
        if render {
            PDFKitRenderer.refuse = request["refuse"] as? Bool ?? false
            if let w = request["width"] as? Double, let h = request["height"] as? Double {
                view.bounds.size = CGSize(width: w, height: h)
                view.layoutSubviews()
            }
            if let scale = request["scale"] as? Double {
                canvas.setZoomScale(scale, animated: false)
                canvas.contentSize = CGSize(width: paper.viewport!.frame.paper.width * scale,
                                            height: paper.viewport!.frame.paper.height * scale)
                canvas.setContentOffset(.zero, animated: false)
                paper.moved()
            }
        }
        paper.draw(paper.bounds)
        await withCheckedContinuation { ready in DispatchQueue.main.async { ready.resume() } }
        guard render else { return nil }
        let bounds = canvas.bounds
        func hit(_ x: CGFloat, _ y: CGFloat) -> Bool {
            canvas.point(inside: CGPoint(x: bounds.minX + x, y: bounds.minY + y), with: nil)
        }
        return ["visible": paper.visible, "failed": paper.failed, "scale": Double(canvas.zoomScale),
                "offset": [Double(canvas.contentOffset.x), Double(canvas.contentOffset.y)],
                "center": hit(bounds.midX - bounds.minX, bounds.midY - bounds.minY), "corner": hit(1, 1)]
    }
}
