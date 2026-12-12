import Foundation

private struct BoundaryEdit: PageSwipeEdit {
    let pageID: UUID
    let session: UUID
}

@main
enum ZoomBoundaryCheck {
    @MainActor
    static func main() {
        let a = UUID(), b = UUID(), session = UUID()
        let paper = CGSize(width: 1000, height: 1250)
        let start = CGPoint(x: 240, y: 600)
        let end = CGPoint(x: 120, y: 600)
        func make(_ width: Int) -> WriterViewport<BoundaryEdit> {
            let size = CGSize(width: width, height: 1200)
            let viewport = PaperViewport(pageID: a, paper: paper, size: size)!
            return WriterViewport(context: .init(session: session, pages: [a, b],
                viewport: viewport, ink: .saved(nil), pencilIdle: true,
                navigationIdle: true, horizontalPanRoom: 0))
        }
        var missed = 0
        for width in 320...900 {
            let writer = make(width)
            let fit = writer.viewport.fitScale
            precondition(writer.request("in", ticket: writer.ticket))
            precondition(writer.request("out", ticket: writer.ticket))
            let token = writer.beginSwipe(session: session, at: start, contact: .finger)
            if width == 405 {
                print("405 fit=\(fit) actual=\(writer.viewport.frame.scale) swipe=\(token != nil)")
            }
            if writer.viewport.frame.scale != fit || token == nil { missed += 1 }
            if let token {
                precondition(writer.releaseSwipe(token, at: end, contact: .finger) == b)
                precondition(writer.releaseSwipe(token, at: end, contact: .finger) == nil)
            }
        }
        precondition(missed == 0, "missed fit/swipe: \(missed)/581")

        // All whole steps below the 8x cap must unwind, repeatedly, without offset drift.
        for width in 320...900 {
            let writer = make(width)
            let initial = writer.viewport.frame
            for depth in 1...9 {
                for _ in 0..<depth { precondition(writer.request("in", ticket: writer.ticket)) }
                for _ in 0..<depth { precondition(writer.request("out", ticket: writer.ticket)) }
                precondition(writer.viewport.frame == initial && writer.magnification == 1)
                precondition(!writer.request("out", ticket: writer.ticket))
            }
        }

        let writer = make(405)
        let boundary = writer.viewport.fitScale * 1.25
        for scale in [boundary.nextDown, boundary, boundary + 4 * boundary.ulp,
                      boundary + 5 * boundary.ulp, boundary * 1.02] {
            let pinch = writer.beginNavigation(session: session, contact: .twoFingers)!
            writer.sample(pinch, scale: scale, offset: .zero)
            writer.endNavigation(pinch, cancelled: false)
            precondition(writer.request("out", ticket: writer.ticket))
            if scale <= boundary + 4 * boundary.ulp {
                precondition(writer.magnification == 1)
            } else {
                precondition(writer.viewport.frame.scale == scale / 1.25 && writer.magnification > 1)
                precondition(writer.beginSwipe(session: session, at: start, contact: .finger) == nil)
                precondition(writer.request("fit", ticket: writer.ticket))
            }
        }
        print("PASS 581 fit and swipe checks, 5229 repeated zoom sequences, 5 boundary cases")
    }
}
