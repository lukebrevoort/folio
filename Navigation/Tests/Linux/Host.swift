// Linux compile doubles for the actual FolioInk.swift bodies. No pixels,
// UIKit arbitration, PencilKit behavior, SDK types or signatures are tested.
import Foundation

final class ExactReply {
    let send: ([String: Any]) -> Void
    init(_ send: @escaping ([String: Any]) -> Void) { self.send = send }
    func fail(_ message: String) { send(["ok": false, "error": message]) }
}
final class Context {
    let data = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    var notices = 0
    func changed(_ key: String) { precondition(key == "writing"); notices += 1 }
}
class ExactModule {
    let context = Context()
    class var views: [String: ExactNativeFactory] { [:] }
    func later(_ request: [String: Any], reply: ExactReply) { fatalError() }
    func destroy() {}
}
struct ExactNativeEvents {}
struct ExactNativeRefusal: Error { init(_ reason: String) {} }
typealias ExactNativeView = UIView
struct ExactNativeFactory {
    let make: (ExactModule, [String: String]) throws -> ExactNativeInstance
    init<M: ExactModule>(for _: M.Type, _ body: @escaping (M, [String: String], ExactNativeEvents) throws -> ExactNativeInstance) {
        make = { try body($0 as! M, $1, ExactNativeEvents()) }
    }
}
class ExactNativeInstance {
    init(events: ExactNativeEvents) {}
    var view: ExactNativeView { fatalError() }
    func setProps(_ props: [String: String]) throws {}
    func destroy() {}
}
struct UndoManager {}
struct UIColor {
    init(red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1) {}
    static let black = Self(), clear = Self()
}
@MainActor class UIView {
    enum Mask: Hashable { case flexibleWidth, flexibleHeight }
    var autoresizingMask: Set<Mask> = []
    var backgroundColor: UIColor?
    var bounds: CGRect
    var isHidden = false, isUserInteractionEnabled = true
    var window: Bool? = true
    var subviews = [UIView]()
    var gestureRecognizers: [UIGestureRecognizer]? = []
    init(frame: CGRect) { bounds = frame == .zero ? CGRect(x: 0, y: 0, width: 800, height: 900) : frame }
    required init?(coder: NSCoder) { nil }
    func addGestureRecognizer(_ gesture: UIGestureRecognizer) { gesture.view = self; gestureRecognizers?.append(gesture) }
    func addSubview(_ view: UIView) { subviews = [view] }
    func didMoveToWindow() {}
    func layoutSubviews() {}
    func removeFromSuperview() { window = nil }
    func resignFirstResponder() {}
    var undoManager: UndoManager? { nil }
}
@MainActor class UIScrollView: UIView {
    var zoomScale: CGFloat = 1
    var contentOffset = CGPoint.zero, contentSize = CGSize.zero, adjustedContentInset = CGPoint.zero
    var isZooming = false, isZoomBouncing = false, isDecelerating = false, isDragging = false
}
class UITouch: NSObject {
    enum Kind { case direct, pencil }
    var type = Kind.direct
    var point = CGPoint(x: 440, y: 360)
    func location(in: UIView?) -> CGPoint { point }
}
struct UIEvent { var allTouches: Set<UITouch>? }
@MainActor class UIGestureRecognizer {
    enum State { case possible, failed }
    weak var view: UIView?
    var state = State.possible
    var cancelsTouchesInView = true, delaysTouchesBegan = true, delaysTouchesEnded = true
    var requiresExclusiveTouchType = true, isEnabled = true
    init(target: Any?, action: Any?) {}
    func canPrevent(_ other: UIGestureRecognizer) -> Bool { true }
    func canBePrevented(by other: UIGestureRecognizer) -> Bool { true }
    func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {}
    func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {}
    func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {}
    func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {}
    func reset() {}
}
protocol PKTool {}
struct PKDrawing {
    // One sentinel byte per synthetic mark. These are never PKDrawing archives.
    var strokes = Data()
    init() {}
    init(data: Data) throws {
        guard !data.contains(255) else { throw CocoaError(.fileReadCorruptFile) }
        strokes = data
    }
    func dataRepresentation() -> Data { strokes }
}
struct PKInkingTool: PKTool {
    enum InkType { case pen, marker; var validWidthRange: ClosedRange<CGFloat> { 1...12 } }
    init(_ kind: InkType, color: UIColor, width: CGFloat) {}
}
struct PKLassoTool: PKTool {}
struct PKEraserTool: PKTool {
    enum Kind { case vector }
    init(_ kind: Kind) {}
}
@MainActor protocol PKCanvasViewDelegate: AnyObject {
    func canvasViewDidBeginUsingTool(_ view: PKCanvasView)
    func canvasViewDidEndUsingTool(_ view: PKCanvasView)
    func canvasViewDrawingDidChange(_ view: PKCanvasView)
}
@MainActor class PKCanvasView: UIScrollView {
    enum Policy { case pencilOnly, anyInput }
    var drawingPolicy = Policy.anyInput
    var tool: any PKTool = PKLassoTool()
    var drawing = PKDrawing()
    weak var delegate: (any PKCanvasViewDelegate)?
}
