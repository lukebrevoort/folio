// Inert Linux host types for compiling the production FolioInk.swift. No
// rendering, touch synthesis, erase algorithm, automatic callbacks or history.
// A drawing is a list of synthetic one-byte stroke identities.
import Foundation

struct PKDrawing {
    var strokes: [UInt8] = []
    init() {}
    init(data: Data) throws { strokes = Array(data) }
    func dataRepresentation() -> Data { Data(strokes) }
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
    var window: UIView? { nil }
    var subviews: [UIView] = []
    let bounds: CGRect
    init(frame: CGRect) { bounds = frame }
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
