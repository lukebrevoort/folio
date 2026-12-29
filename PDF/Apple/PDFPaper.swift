#if os(iOS)
import Foundation
import UIKit
import PencilKit

/// A surface-sized, noninteractive background. The existing PKCanvasView is
/// the sole scroll and gesture owner. No page image enters the ink archive.
@MainActor
final class PDFPaper: UIView {
    private let renderer: PDFKitRenderer
    private let binding: PDFUnderlay.Binding
    private weak var canvas: PKCanvasView?
    private var pending: PDFUnderlay.Placement?
    private var painted: PDFUnderlay.Placement?
    // Intermediate tray sizes can clamp a panned center to an edge. Resize
    // from the last user transform until a new pan, pinch or Fit replaces it.
    private var resizeSource: PaperViewport?
    private var updating = false
    private let clip = UIView()
    private(set) var viewport: PaperViewport?
    private(set) var failed = false
    var onChange: (() -> Void)?

    init?(renderer: PDFKitRenderer, book: UUID, page: UUID, visit: UUID,
          canvas: PKCanvasView, previous: PaperViewport?) {
        guard let binding = renderer.underlay.bind(book: book, pageID: page, visit: visit) else { return nil }
        self.renderer = renderer
        self.binding = binding
        self.canvas = canvas
        if previous?.pageID == page && previous?.frame.paper == binding.page.geometry.paperSize {
            viewport = previous
        }
        super.init(frame: .zero)
        isOpaque = false
        isUserInteractionEnabled = false
        backgroundColor = .clear
        contentMode = .redraw
        canvas.isOpaque = false
        canvas.isHidden = true
        canvas.isUserInteractionEnabled = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.bounces = false
        canvas.bouncesZoom = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        clip.backgroundColor = .black
        canvas.mask = clip
    }

    required init?(coder: NSCoder) { nil }

    func preserved(page: UUID, visit: UUID?) -> PaperViewport? {
        binding.visit == visit && binding.page.id == page ? viewport : nil
    }

    private func sample() -> PaperViewport? {
        guard let canvas, canvas.bounds.size == bounds.size, let viewport else { return nil }
        return viewport.measured(size: canvas.bounds.size, scale: canvas.zoomScale, offset: canvas.contentOffset)
    }

    var visible: Bool {
        guard !failed, !isHidden, window != nil, canvas?.window === window,
              let painted, let live = sample() else { return false }
        return renderer.underlay.accepts(painted, live: live)
    }

    /// A mask clips pixels, but does not reject new touches in the
    /// surrounding gutter. Require the live, painted paper for a new hit.
    func containsCanvasPoint(_ point: CGPoint) -> Bool {
        guard visible, let canvas, let painted else { return false }
        let local = CGPoint(x: point.x - canvas.bounds.minX, y: point.y - canvas.bounds.minY)
        return painted.paperPoint(at: local) != nil
    }

    /// Give the selection layer the same origin and extent as the
    /// visible sheet. A surrounding gutter is never editable paper.
    var area: CGRect? { visible ? painted?.visibleRect : nil }

    var fitted: PaperViewport? {
        guard visible, let canvas else { return nil }
        return sample()?.fittedForTurn(minimum: canvas.minimumZoomScale, content: canvas.contentSize)
    }

    // Reuse the same scale limits, centering and clip as initial layout.
    func resetToFit() -> Bool {
        guard visible, !updating, viewport != nil else { return false }
        resizeSource = nil
        viewport?.reset()
        pending = nil
        resize(to: frame)
        #if canImport(UIKit)
        layer.displayIfNeeded()
        #else
        draw(bounds)
        #endif
        return fitted != nil
    }

    /// Called from the host's layout pass, including rotation and the page tray.
    func resize(to rect: CGRect) {
        guard !updating, let canvas, !rect.isEmpty else { return }
        let size = rect.size
        // A history replacement may bring a viewport of the same size.
        // Its new canvas still needs the saved zoom and content offset.
        let changed = bounds.size != size || pending == nil
        updating = true
        frame = rect
        canvas.frame = rect
        if changed {
            if viewport == nil {
                viewport = PaperViewport(pageID: binding.page.id, paper: binding.page.geometry.paperSize, size: size)
            }
            if resizeSource == nil { resizeSource = viewport }
            viewport = resizeSource
            viewport?.resize(to: size)
            if let viewport {
                let fresh = viewport.frame
                canvas.maximumZoomScale = max(canvas.minimumZoomScale, viewport.maximumScale)
                canvas.minimumZoomScale = viewport.fitScale
                canvas.maximumZoomScale = viewport.maximumScale
                canvas.setZoomScale(fresh.scale, animated: false)
                canvas.contentSize = CGSize(width: fresh.paper.width * fresh.scale,
                                            height: fresh.paper.height * fresh.scale)
                center(canvas)
                canvas.setContentOffset(fresh.offset, animated: false)
            }
        }
        updating = false
        moved()
    }

    private func center(_ canvas: PKCanvasView) {
        let paper = binding.page.geometry.paperSize
        let x = max(0, (canvas.bounds.width - paper.width * canvas.zoomScale) / 2)
        let y = max(0, (canvas.bounds.height - paper.height * canvas.zoomScale) / 2)
        let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if canvas.contentInset != inset { canvas.contentInset = inset }
        let point = canvas.contentOffset
        let offset = CGPoint(x: x > 0 ? -x : point.x, y: y > 0 ? -y : point.y)
        if offset != point { canvas.setContentOffset(offset, animated: false) }
    }

    func moved() {
        guard !updating, let canvas, !bounds.isEmpty, bounds.size == canvas.bounds.size else { return }
        updating = true
        defer { updating = false }
        center(canvas)
        guard let live = sample() else {
            pending = nil
            setNeedsDisplay()
            return
        }
        if viewport?.frame != live.frame { resizeSource = nil }
        viewport = live
        if let pending, renderer.underlay.accepts(pending, live: live), !failed { return }
        pending = renderer.underlay.place(binding, in: live)
        if let pending {
            // The scroll view's local bounds origin is its content offset.
            clip.frame = pending.visibleRect.offsetBy(dx: canvas.bounds.minX, dy: canvas.bounds.minY)
        }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let canvas, window != nil, !bounds.isEmpty else { return }
        let wasFailed = failed
        let prior = painted
        do {
            guard let context = UIGraphicsGetCurrentContext(), let live = sample() else {
                throw PDFImportError.unavailable
            }
            if pending.map({ !renderer.underlay.accepts($0, live: live) }) ?? true { moved() }
            guard let pending, let fresh = sample() else { throw PDFImportError.unavailable }
            try renderer.draw(pending, live: fresh, in: context)
            painted = pending
            failed = false
        } catch {
            painted = nil
            failed = true
        }
        canvas.isHidden = failed
        if failed { canvas.isUserInteractionEnabled = false }
        // A scroll or rotation can have retired the previous placement
        // and reported the canvas as unmounted before this draw.
        if wasFailed != failed || prior != painted {
            DispatchQueue.main.async { [weak self] in self?.onChange?() }
        }
    }

    func detach() {
        onChange = nil
        renderer.underlay.detach(binding)
        canvas?.mask = nil
        canvas = nil
        pending = nil
        painted = nil
        removeFromSuperview()
    }
}
#endif
