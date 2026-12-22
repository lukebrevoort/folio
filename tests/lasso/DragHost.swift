import Foundation

// Linux-only image records. Exercise the presentation code without claiming
// UIKit compositing or rasterizing handwriting in a substitute browser canvas.
struct PreviewImage {
    let strokes: [Mark]
    let rect: CGRect
    let scale: CGFloat
}

extension PKDrawing {
    init(strokes: [Mark]) { self.init(); self.strokes = strokes }
    func image(from rect: CGRect, scale: CGFloat) -> PreviewImage {
        PreviewImage(strokes: strokes, rect: rect, scale: scale)
    }
}

@MainActor
final class UIImageView: UIView {
    var image: PreviewImage?
    var frame = CGRect.zero
    var clipsToBounds = false
    convenience init() { self.init(frame: .zero) }

    // Project the recorded drawing region into the actual destination frame.
    var marks: [Mark] {
        guard let image else { return [] }
        let x = frame.width / image.rect.width, y = frame.height / image.rect.height
        return image.strokes.map { stroke in
            var projected = stroke
            projected.box = CGRect(x: frame.minX + (stroke.box.minX - image.rect.minX) * x,
                                   y: frame.minY + (stroke.box.minY - image.rect.minY) * y,
                                   width: stroke.box.width * x, height: stroke.box.height * y)
            return projected
        }
    }
}

extension UIView {
    struct Traits {
        let displayScale: CGFloat = 2
        func performAsCurrent(_ body: () -> Void) { body() }
    }
    var traitCollection: Traits { Traits() }
    func insertSubview(_ child: UIView, belowSubview sibling: UIView) {
        precondition(subviews.last === sibling)
        addSubview(child)
        subviews.swapAt(subviews.count - 1, subviews.count - 2)
    }
}

extension PKCanvasView {
    private static var opacity = [ObjectIdentifier: CGFloat]()
    var alpha: CGFloat {
        get { Self.opacity[ObjectIdentifier(self)] ?? 1 }
        set { Self.opacity[ObjectIdentifier(self)] = newValue == 1 ? nil : newValue }
    }
}
