// Test-only UIKit gesture surface, shared by the navigation and Lasso probes.
import Foundation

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
    var numberOfTouches = 0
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
