// Inert Linux host types for compiling the production FolioInk.swift. No
// rendering, touch synthesis, erase algorithm, automatic callbacks or history.
// A drawing is a list of synthetic one-byte stroke identities.
import Foundation

struct PKDrawing {
    var strokes: [UInt8] = []
    var bounds: CGRect { CGRect(x: -5, y: 9, width: 900, height: 1300) }
    func image(from rect: CGRect, scale: CGFloat) -> FixtureRaster {
        precondition(rect.contains(bounds) && rect.width * scale <= 144.01 && rect.height * scale <= 180.01)
        return FixtureRaster(strokes: strokes)
    }
    init() {}
    init(data: Data) throws { strokes = Array(data) }
    func dataRepresentation() -> Data { Data(strokes) }
}

// Distinct synthetic file markers for checking the receipt-to-tile binding.
// The Linux host cannot render a PencilKit drawing.
struct FixtureRaster {
    let strokes: [UInt8]
    func pngData() -> Data? {
        let data: String
        switch strokes {
        case [253]: return Data(repeating: 7, count: 131072) // grid byte-budget stress only
        case [255]: return nil
        case [254]: return Data(repeating: 0, count: 131073)
        case [22]: data = "iVBORw0KGgoAAAANSUhEUgAAACQAAAAtCAIAAABJbV4HAAAATElEQVR4nGP4/+8X3RDDqGWjwTiaQEbzGa1KEB41UwiiirJRy0aDcTSBjOaz0RJktGwcrWJGK8+R3iygLhq1bDQYRxPIaD77NTRKEAD5VXHM4SlECwAAAABJRU5ErkJggg=="
        case [99]: data = "iVBORw0KGgoAAAANSUhEUgAAACQAAAAtCAIAAABJbV4HAAAAiklEQVR4nO3W0Q2AIAwE0A7gHG7A/nvxoQ4g0mshl4CX9JPyktoW7b4qLUyYyqgG+e2cHWd5x3ysySRIG2RCZA9zr4t6nxh+C37Sx6LtE8YSHx9JcTBQArMaWHqM3MQeFpKQXGF7lZHRjdQ5Y28Q6m5kb33qe8Z+qXFy2b+rWSFMZVSDaM7qGhvkAZ9Jzb0S4O/rAAAAAElFTkSuQmCC"
        case [11]: data = "iVBORw0KGgoAAAANSUhEUgAAACQAAAAtCAIAAABJbV4HAAAAjElEQVR4nO3WzQ3AIAiAUQdwDjdw/716sD00MU1DEPzh9CUcG56iUtLdrrBIYJSRC8I7o4Ms9sZcalAjzqW+cRbrzDeOYD9gxRtgYuppT8P0jBOejBnX7t1iWkzh+ljDjMWxezLmOnb7EndOV8Mtbh7ldG//3BiKdTIOEwOMMnJBeGd0EHojv5jmq8EDl98Lmxm/t0YAAAAASUVORK5CYII="
        default: data = "iVBORw0KGgoAAAANSUhEUgAAACQAAAAtCAIAAABJbV4HAAAAkUlEQVR4nO3WwQ3AIAgFUAZwDjdw/716qD00MU1DEAS5+BOODQ+pEqjfV1oQMLQRFwTvDBPEORtLbUmDuNT2xl5sMN/Ygv0AjzfB2NTLnoTJGRc8HlPWbj0iOVOYPpYwZXP0Ho+Zfru+xMjtanrE4FVO9uL3xlRskAaMnYdyTCs4ENsRwNBGXBC8M0yQftBsfADrLojcyOzPIwAAAABJRU5ErkJggg=="
        }
        return Data(base64Encoded: data)
    }
}

protocol PKTool {}
struct PKInkingTool: PKTool {
    enum InkType {
        case pen, marker
        var validWidthRange: ClosedRange<CGFloat> { 0.5...12 }
    }
    init(_ type: InkType, color: UIColor, width: CGFloat) {}
}
struct PKEraserTool: PKTool {
    enum Kind { case vector }
    init(_ kind: Kind) {}
}
struct PKLassoTool: PKTool {}
struct UIColor {
    static let black = UIColor(), clear = UIColor()
    init() {}
    init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {}
}
final class UndoManager {}

@MainActor class UIView {
    enum Sizing { case flexibleWidth, flexibleHeight }
    var autoresizingMask: [Sizing] = []
    var backgroundColor: UIColor?
    var isHidden = false
    var isUserInteractionEnabled = true
    enum Direction { case leftToRight, rightToLeft }
    var effectiveUserInterfaceLayoutDirection = Direction.leftToRight
    var attached = true
    var window: UIView? { attached ? self : nil }
    var subviews: [UIView] = []
    let bounds: CGRect
    init(frame: CGRect) {
        // A real surface receives nonzero bounds from layout before a Pages tap.
        bounds = frame == .zero ? CGRect(x: 0, y: 0, width: 1032, height: 1240) : frame
    }
    func addSubview(_ child: UIView) { subviews.append(child) }
    func removeFromSuperview() {}
    func resignFirstResponder() {}
    func didMoveToWindow() {}
    func layoutSubviews() {}
}
@MainActor protocol PKCanvasViewDelegate: AnyObject {
    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView)
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView)
    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView)
}
@MainActor class PKCanvasView: UIView {
    struct DrawingGesture {
        enum State { case possible, began, changed, cancelled, ended }
        var state = State.possible
    }
    var drawingGestureRecognizer = DrawingGesture()
    var zoomScale: CGFloat = 1
    var contentOffset = CGPoint.zero
    var contentSize = CGSize.zero
    var isZooming = false, isZoomBouncing = false, isDragging = false, isDecelerating = false
    var adjustedContentInset = (left: CGFloat.zero, right: CGFloat.zero)
    enum Policy { case pencilOnly }
    var drawingPolicy: Policy = .pencilOnly
    weak var delegate: (any PKCanvasViewDelegate)?
    var drawing = PKDrawing()
    var tool: any PKTool = PKLassoTool()
    var undoManager: UndoManager? { nil }
}

struct ExactNativeRefusal: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
struct ExactReply {
    let send: ([String: Any]) -> Void
    func fail(_ message: String) { fatalError(message) }
}
struct ExactContext {
    let data: URL
    var syntheticContacts = false
    func changed(_ topic: String) {}
}
class ExactModule {
    let context: ExactContext
    init(context: ExactContext) { self.context = context }
    class var views: [String: ExactNativeFactory] { [:] }
    func later(_ request: [String: Any], reply: ExactReply) { fatalError() }
    func destroy() {}
}
typealias ExactNativeView = UIView
struct ExactNativeFactory {
    typealias Make = (FolioInkModule, [String: String], ExactNativeEvents) throws -> ExactNativeInstance
    let make: Make
    init(for type: FolioInkModule.Type, _ make: @escaping Make) { self.make = make }
}
struct ExactNativeEvents {}
class ExactNativeInstance {
    init(events: ExactNativeEvents) {}
    var view: ExactNativeView { fatalError() }
    func setProps(_ props: [String: String]) throws {}
    func destroy() {}
}
