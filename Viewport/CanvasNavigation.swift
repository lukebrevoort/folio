#if canImport(UIKit) && canImport(PencilKit)
import UIKit
import PencilKit

extension PaperViewport {
    /// Configure a fresh, laid-out PKCanvasView before attaching the existing ink delegate.
    @MainActor
    func configure(_ canvas: PKCanvasView) {
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        canvas.panGestureRecognizer.allowedTouchTypes = fingers
        canvas.panGestureRecognizer.minimumNumberOfTouches = 2
        canvas.isScrollEnabled = true
        canvas.bounces = false
        canvas.bouncesZoom = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.contentSize = frame.paper
        restore(canvas)
        // The pinch recognizer can be created when zoom is enabled.
        canvas.pinchGestureRecognizer?.allowedTouchTypes = fingers
    }

    /// Use between interactions for rotation, replacement, cancellation or Fit.
    @MainActor
    func restore(_ canvas: PKCanvasView) {
        canvas.maximumZoomScale = max(canvas.minimumZoomScale, maximumScale)
        canvas.minimumZoomScale = fitScale
        canvas.maximumZoomScale = maximumScale
        canvas.setZoomScale(frame.scale, animated: false)
        centerPaper(canvas)
        canvas.setContentOffset(frame.offset, animated: false)
    }

    /// Also call during scrollViewDidZoom. Avoid writing zoom or offset during tracking.
    @MainActor
    func centerPaper(_ canvas: PKCanvasView) {
        let margin = frame.insets
        let target = UIEdgeInsets(top: margin.y, left: margin.x, bottom: margin.y, right: margin.x)
        if canvas.contentInset != target { canvas.contentInset = target }
    }
}
#endif
