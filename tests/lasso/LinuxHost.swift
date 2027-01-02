import Foundation

// Linux test host only. Compile the production module and surface bodies
// against value-only view doubles. No native hit testing or PencilKit proof.
typealias Message = [String: Any]
final class ExactModuleContext {
    let data: URL
    var changes = 0
    var observeChange: (() -> Void)?
    init(_ data: URL) { self.data = data }
    func changed(_ name: String) {
        precondition(name == "writing")
        changes += 1
        observeChange?()
    }
}

final class ExactReply {
    let resolve: (Message) -> Void
    init(_ resolve: @escaping (Message) -> Void) { self.resolve = resolve }
    func send(_ value: Message) {
        precondition(JSONSerialization.isValidJSONObject(value))
        resolve(value)
    }
    func fail(_ reason: String) { send(["ok": false, "error": reason]) }
}

class ExactModule {
    class var views: [String: ExactNativeFactory] { [:] }
    let context: ExactModuleContext
    required init(context: ExactModuleContext) { self.context = context }
    func later(_ request: Message, reply: ExactReply) { fatalError() }
    func destroy() {}
}

struct ExactNativeFactory {
    let make: (ExactModule, [String: String]) throws -> ExactNativeInstance
    init<M: ExactModule>(for: M.Type, _ f: @escaping (M, [String: String], ExactNativeEvents) throws -> ExactNativeInstance) {
        make = { try f($0 as! M, $1, ExactNativeEvents()) }
    }
}
struct ExactNativeEvents {}
struct ExactNativeRefusal: Error {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}
typealias ExactNativeView = UIView
class ExactNativeInstance {
    init(events: ExactNativeEvents) {}
    var view: ExactNativeView { fatalError() }
    func setProps(_ props: [String: String]) throws {}
    func destroy() {}
}

struct UIColor: Equatable {
    let components: [CGFloat]
    init(red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1) {
        components = [red, green, blue, alpha]
    }
    static let black = UIColor(), clear = UIColor(alpha: 0)
}
// Count host requests only. Linux has no physical feedback in this fixture.
@MainActor struct UISelectionFeedbackGenerator {
    private(set) static var requests = 0
    func selectionChanged() { Self.requests += 1 }
}

struct UndoManager {}
@MainActor class UIView {
    enum Resize { case flexibleWidth, flexibleHeight }
    var autoresizingMask: [Resize] = []
    var backgroundColor = UIColor.clear
    var bounds: CGRect
    var isHidden = false
    var isUserInteractionEnabled = true
    var window: Bool?
    var subviews: [UIView] = []
    weak var parent: UIView?
    var gestureRecognizers: [UIGestureRecognizer]? = []
    func addGestureRecognizer(_ gesture: UIGestureRecognizer) {
        gesture.view = self
        gestureRecognizers?.append(gesture)
    }
    init(frame: CGRect) {
        bounds = frame
        #if NAVIGATION_TEST
        if frame == .zero { bounds.size = CGSize(width: 800, height: 900) }
        window = true
        #endif
    }
    required init?(coder: NSCoder) { nil }
    func didMoveToWindow() {}
    func layoutSubviews() {}
    func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { isUserInteractionEnabled && !isHidden ? self : nil }
    func addSubview(_ v: UIView) {
        v.parent = self
        v.window = window
        subviews.append(v)
    }
    func removeFromSuperview() {
        window = nil
        parent?.subviews.removeAll { $0 === self }
    }
    func resignFirstResponder() {}
    var undoManager: UndoManager? { nil }
}
protocol PKTool {}
struct PKInkingTool: PKTool, Equatable {
    enum InkType {
        case pen, pencil, marker
        var validWidthRange: ClosedRange<CGFloat> {
            switch self {
            case .pen: return 0.878...25.66
            case .pencil: return 2.4...16
            case .marker: return 7.5...60
            }
        }
    }
    let inkType: InkType, color: UIColor, width: CGFloat
    init(_ ink: InkType, color: UIColor, width: CGFloat) {
        inkType = ink
        self.color = color
        self.width = width
    }
}
struct PKEraserTool: PKTool {
    enum Kind { case vector, bitmap }
    let eraserType: Kind
    init(_ kind: Kind) { eraserType = kind }
}
struct PKLassoTool: PKTool {}
struct PKDrawing: Equatable {
    var strokes: [Mark] = []
    init() {}
    init(data: Data) throws { strokes = try Marks.read(data) }
    @MainActor static var dropMasks = false
    @MainActor static var encodes = 0
    @MainActor func dataRepresentation() -> Data {
        Self.encodes += 1
        guard Self.dropMasks else { return try! Marks.write(strokes) }
        return try! Marks.write(strokes.map { mark in
            var flattened = mark
            flattened.notch = nil
            return flattened
        })
    }
}
typealias PencilLasso = InkLasso<Marks>
@MainActor protocol PKCanvasViewDelegate: AnyObject {
    func canvasViewDidBeginUsingTool(_ view: PKCanvasView)
    func canvasViewDidEndUsingTool(_ view: PKCanvasView)
    func canvasViewDrawingDidChange(_ view: PKCanvasView)
}
@MainActor class UIScrollView: UIView {
    var minimumZoomScale: CGFloat = 1, maximumZoomScale: CGFloat = 1
    var bounces = true, bouncesZoom = true
    var contentSize = CGSize.zero, adjustedContentInset = CGPoint.zero
    var isZooming = false, isZoomBouncing = false, isDecelerating = false, isDragging = false
    #if NAVIGATION_TEST
    var contentOffset = CGPoint.zero
    var zoomScale: CGFloat = 1
    #else
    var contentOffset = CGPoint(x: 10, y: 20)
    var zoomScale: CGFloat = 2
    #endif
}
@MainActor class PKCanvasView: UIScrollView {
    let drawingGestureRecognizer = UIGestureRecognizer(target: nil, action: nil)
    enum Policy { case pencilOnly, anyInput }
    weak var delegate: PKCanvasViewDelegate?
    var refuseEraser = false
    var refusePen = false
    private var installed: any PKTool = PKInkingTool(.pen, color: .black, width: 3)
    var tool: any PKTool {
        get { installed }
        set {
            if refuseEraser && newValue is PKEraserTool { return }
            if refusePen && newValue is PKInkingTool { return }
            installed = newValue
        }
    }
    var drawingPolicy: Policy = .pencilOnly
    #if NAVIGATION_TEST
    // Navigation controls notification explicitly, including a pending final sample.
    var drawing = PKDrawing()
    #else
    var drawing = PKDrawing() { didSet { delegate?.canvasViewDrawingDidChange(self) } }
    #endif
}
