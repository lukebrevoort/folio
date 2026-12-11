import Foundation

@main
enum ViewportCheck {
    static func main() {
        let paper = CGSize(width: 1000, height: 1500)
        let portrait = CGSize(width: 800, height: 1200)
        let landscape = CGSize(width: 1200, height: 800)
        var a = PaperViewport(pageID: UUID(), paper: paper, size: portrait)!
        var b = PaperViewport(pageID: UUID(), paper: paper, size: landscape)!
        let original = a.frame
        let other = b.frame
        precondition(original.scale == 0.8 && original.offset == .zero)
        precondition(abs(other.insets.x - 333.3333333333333) < 1e-8)
        precondition(other.offset.x == -other.insets.x)
        precondition(other.paperPoint(.zero).x < 0) // margin is outside the page
        let mark = CGPoint(x: 250, y: 500)
        let anchor = original.viewPoint(mark)
        precondition(anchor == CGPoint(x: 200, y: 400))

        let pinch = a.begin()
        precondition(a.begin() == pinch)
        a.sample(pinch, scale: 1.6, offset: anchor)
        precondition(a.frame.viewPoint(mark) == anchor)
        a.sample(pinch, scale: 1.6, offset: CGPoint(x: 400, y: 400))
        precondition(a.frame.viewPoint(mark) == CGPoint(x: 0, y: 400))
        a.end(pinch, cancelled: false)
        let settled = a.frame
        let pan = a.begin()
        a.sample(pan, scale: 100, offset: CGPoint(x: -1000, y: 1e30))
        precondition(a.frame.scale == 6.4 && a.frame.offset == CGPoint(x: 0, y: 8400))
        a.end(pan, cancelled: true)
        precondition(a.frame == settled)
        let bToken = b.begin()
        b.sample(pan, scale: 4, offset: anchor)
        b.end(pan, cancelled: false)
        precondition(b.frame == other && a.pageID != b.pageID)
        b.sample(bToken, scale: 2, offset: anchor)
        b.end(bToken, cancelled: false)
        precondition(b.frame.offset == anchor && a.frame == settled)

        let stale = a.begin()
        a.sample(stale, scale: 3, offset: .zero)
        a.detach()
        let fresh = a.begin()
        a.sample(stale, scale: 2, offset: .zero)
        a.end(stale, cancelled: false)
        precondition(a.frame == settled)
        a.sample(fresh, scale: 3, offset: .zero)
        precondition(a.frame.scale == 3)
        a.resize(to: landscape)
        let rotated = a.frame
        precondition(rotated.scale == other.scale * 2)
        let center = rotated.paperPoint(CGPoint(x: 600, y: 400))
        precondition(abs(center.x - 500) < 1e-8 && abs(center.y - 625) < 1e-8)
        a.sample(fresh, scale: 4, offset: .zero)
        precondition(a.frame == rotated)
        a.resize(to: portrait)
        precondition(a.frame.scale == settled.scale)
        precondition(abs(a.frame.offset.x - settled.offset.x) < 1e-8)
        precondition(abs(a.frame.offset.y - settled.offset.y) < 1e-8)
        let reset = a.begin()
        a.reset()
        a.sample(reset, scale: 4, offset: anchor)
        precondition(a.frame == original)

        for bad in [CGFloat.nan, .infinity, -.infinity, 0, -1, 1e20] {
            let invalid = CGSize(width: bad, height: 400)
            precondition(PaperViewport(pageID: UUID(), paper: invalid, size: portrait) == nil)
            a.resize(to: invalid)
            precondition(a.frame == original)
        }
        let token = a.begin()
        a.sample(token, scale: .nan, offset: .zero)
        a.sample(token, scale: 2, offset: CGPoint(x: CGFloat.infinity, y: 3))
        precondition(a.frame == original)
        a.end(token, cancelled: true)

        var count = 0
        for size in [portrait, landscape, CGSize(width: 320, height: 900)] {
            a.resize(to: size)
            let gesture = a.begin()
            for factor: CGFloat in [0.01, 1, 1.25, 2, 8, 100] {
                for offset: CGFloat in [-1e30, 0, 50, 1e30] {
                    a.sample(gesture, scale: factor * a.fitScale, offset: CGPoint(x: offset, y: offset))
                    let f = a.frame
                    precondition(f.scale == min(8, max(1, factor)) * a.fitScale)
                    for (origin, margin, extent, visible) in [
                        (f.offset.x, f.insets.x, paper.width * f.scale, size.width),
                        (f.offset.y, f.insets.y, paper.height * f.scale, size.height)
                    ] {
                        if extent < visible { precondition(origin == -margin) }
                        else { precondition(origin >= 0 && origin <= extent - visible) }
                    }
                    for point in [CGPoint.zero, mark, CGPoint(x: paper.width, y: paper.height)] {
                        let roundTrip = f.paperPoint(f.viewPoint(point))
                        precondition(abs(roundTrip.x - point.x) < 1e-8 && abs(roundTrip.y - point.y) < 1e-8)
                        count += 1
                    }
                }
            }
            a.end(gesture, cancelled: false)
        }
        precondition(count == 216)
        print("PASS 216 round trips, 72 bounded frames, fit, pinch anchor, pan, cancellation, page isolation, replacement, rotation and invalid inputs")
    }
}
