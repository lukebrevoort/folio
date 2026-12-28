import Foundation

/// Drawing points are immutable. The viewport describes their presentation in local view points.
struct PaperViewport {
    struct Frame: Equatable {
        let scale: CGFloat
        let offset: CGPoint
        let size: CGSize
        let paper: CGSize

        var insets: CGPoint {
            CGPoint(x: max(0, (size.width - paper.width * scale) / 2),
                    y: max(0, (size.height - paper.height * scale) / 2))
        }

        func viewPoint(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x * scale - offset.x, y: point.y * scale - offset.y)
        }

        func paperPoint(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x + offset.x) / scale, y: (point.y + offset.y) / scale)
        }
    }

    /// One token for the entire overlapping pinch/pan interaction.
    struct Interaction: Equatable {
        fileprivate let id = UUID()
    }

    let pageID: UUID
    private(set) var frame: Frame
    private var start: (Interaction, Frame)?

    private static let zoomLimit: CGFloat = 8
    var fitScale: CGFloat { Self.fit(frame.paper, frame.size) }
    var maximumScale: CGFloat { fitScale * Self.zoomLimit }

    init?(pageID: UUID, paper: CGSize, size: CGSize) {
        guard Self.valid(paper), Self.valid(size) else { return nil }
        self.pageID = pageID
        frame = Frame(scale: Self.fit(paper, size), offset: .zero, size: size, paper: paper)
        reset()
    }

    // Reject transient zero-sized layouts and unreasonable geometry before multiplying.
    private static func valid(_ size: CGSize) -> Bool {
        (1...1_000_000).contains(size.width) && (1...1_000_000).contains(size.height)
    }

    private static func fit(_ paper: CGSize, _ size: CGSize) -> CGFloat {
        min(size.width / paper.width, size.height / paper.height)
    }

    private mutating func place(scale: CGFloat, offset: CGPoint) {
        func axis(_ proposed: CGFloat, _ extent: CGFloat, _ visible: CGFloat) -> CGFloat {
            let excess = extent * scale - visible
            return excess < 0 ? excess / 2 : min(max(0, proposed), excess)
        }
        frame = Frame(scale: scale,
                      offset: CGPoint(x: axis(offset.x, frame.paper.width, frame.size.width),
                                      y: axis(offset.y, frame.paper.height, frame.size.height)),
                      size: frame.size, paper: frame.paper)
    }

    mutating func reset() {
        start = nil
        place(scale: fitScale, offset: .zero)
    }

    /// Preserve the last settled center and magnification relative to fit across rotation.
    mutating func resize(to size: CGSize) {
        guard Self.valid(size), size != frame.size else { return }
        let old = start?.1 ?? frame
        let center = old.paperPoint(CGPoint(x: old.size.width / 2, y: old.size.height / 2))
        let scale = Self.fit(old.paper, size) * min(max(old.scale / fitScale, 1), Self.zoomLimit)
        start = nil
        frame = Frame(scale: scale, offset: .zero, size: size, paper: old.paper)
        place(scale: scale,
              offset: CGPoint(x: center.x * scale - size.width / 2, y: center.y * scale - size.height / 2))
    }

    /// Invalidate callbacks even on same-page canvas replacement.
    mutating func detach() {
        if let start { end(start.0, cancelled: true) }
    }

    mutating func begin() -> Interaction {
        if let start { return start.0 }
        let token = Interaction()
        start = (token, frame)
        return token
    }

    /// UIKit owns focal-point zoom and panning. Sample its absolute result, never gesture deltas.
    mutating func sample(_ token: Interaction, scale: CGFloat, offset: CGPoint) {
        guard token == start?.0, scale.isFinite, scale > 0,
              offset.x.isFinite, offset.y.isFinite else { return }
        place(scale: min(max(scale, fitScale), maximumScale), offset: offset)
    }

    mutating func end(_ token: Interaction, cancelled: Bool) {
        guard let (current, previous) = start, token == current else { return }
        if cancelled { frame = previous }
        start = nil
    }

    /// Use an actual, simultaneously measured canvas transform for drawing.
    /// Scroll views can round content extents to device pixels. Never replace
    /// a measured offset by a clamped value under the ink.
    func measured(size: CGSize, scale: CGFloat, offset: CGPoint) -> Self? {
        guard size == frame.size, scale.isFinite, scale > 0, offset.x.isFinite, offset.y.isFinite,
              scale >= fitScale * 0.999999, scale <= maximumScale * 1.000001 else { return nil }
        var copy = self
        copy.start = nil
        copy.place(scale: scale, offset: offset)
        guard abs(copy.frame.offset.x - offset.x) <= 0.5,
              abs(copy.frame.offset.y - offset.y) <= 0.5 else { return nil }
        copy.frame = Frame(scale: scale, offset: offset, size: size, paper: frame.paper)
        return copy
    }

    /// The canvas must already be settled at its minimum zoom. Normalize
    /// subpixel rounding only for the turn policy, never for rendering.
    func fittedForTurn(minimum: CGFloat, content: CGSize) -> Self? {
        guard minimum == frame.scale, abs(frame.scale - fitScale) <= fitScale * 0.000001,
              abs(content.width - frame.scale * frame.paper.width) <= 0.5,
              abs(content.height - frame.scale * frame.paper.height) <= 0.5,
              let fit = PaperViewport(pageID: pageID, paper: frame.paper, size: frame.size),
              abs(fit.frame.offset.x - frame.offset.x) <= 0.5,
              abs(fit.frame.offset.y - frame.offset.y) <= 0.5 else { return nil }
        return fit
    }
}
