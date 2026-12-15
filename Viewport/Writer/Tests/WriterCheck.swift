import Foundation

private struct Edit: PageSwipeEdit {
    let pageID: UUID
    let session: UUID
    let id = UUID()
}

@main
enum WriterCheck {
    @MainActor
    static func main() {
        let a = UUID(), b = UUID(), session = UUID()
        let size = CGSize(width: 800, height: 1000)
        let paper = CGSize(width: 1000, height: 1250)
        let viewport = PaperViewport(pageID: a, paper: paper, size: size)!
        let writer = WriterViewport<Edit>(context: .init(
            session: session, pages: [a, b], viewport: viewport, ink: .saved(nil),
            pencilIdle: true, navigationIdle: true, horizontalPanRoom: 0))
        let start = CGPoint(x: 350, y: 500), left = CGPoint(x: 200, y: 500)
        func finger() -> PageSwipe<Edit>.Token? {
            writer.beginSwipe(session: session, at: start, contact: .finger)
        }
        func navigate() -> PaperViewport.Interaction {
            writer.beginNavigation(session: session, contact: .twoFingers)!
        }
        func update(idle: Bool = true, ink: PageSwipe<Edit>.Ink = .saved(nil), room: CGFloat = 0) {
            writer.update(session: session, pencilIdle: idle, navigationIdle: true,
                          ink: ink, horizontalPanRoom: room)
        }
        func press(_ command: String) -> Bool { writer.request(command, ticket: writer.ticket) }
        precondition(!press("out") && !press("fit") && !press("unknown"))
        let turn = finger()!
        precondition(writer.releaseSwipe(turn, at: left, contact: .finger) == b)
        precondition(writer.releaseSwipe(turn, at: left, contact: .finger) == nil)

        // One contact becomes two at fit. Releasing either must not turn the page.
        let beforePinch = writer.ticket
        let cancelledTurn = finger()!
        let fitPan = navigate()
        writer.sample(fitPan, scale: viewport.fitScale, offset: left)
        writer.endNavigation(fitPan, cancelled: false)
        precondition(writer.viewport.frame == viewport.frame)
        precondition(writer.releaseSwipe(cancelledTurn, at: left, contact: .finger) == nil)
        precondition(!writer.request("in", ticket: beforePinch))
        let lost = finger()!
        let pinch = navigate()
        precondition(navigate() == pinch && writer.disabled && !press("in"))
        precondition(writer.releaseSwipe(lost, at: left, contact: .finger) == nil)
        let mark = viewport.frame.paperPoint(start)
        let zoom = viewport.fitScale * 2
        // The canvas reports the absolute offset for a pinch about this off-center point.
        writer.sample(pinch, scale: zoom, offset: start)
        update(room: 800)
        precondition(writer.viewport.frame.viewPoint(mark) == start)
        writer.sample(pinch, scale: zoom, offset: CGPoint(x: 420, y: 530))
        precondition(writer.viewport.frame.viewPoint(mark) == CGPoint(x: 280, y: 470))
        writer.endNavigation(pinch, cancelled: false)
        update()
        precondition(writer.magnification == 2 && finger() == nil)
        let panned = writer.viewport.frame
        let pan = navigate()
        precondition(finger() == nil && writer.disabled)
        writer.sample(pan, scale: zoom, offset: .zero)
        writer.sample(pinch, scale: 1, offset: start)
        writer.endNavigation(pinch, cancelled: false)
        precondition(writer.viewport.frame.offset == .zero && writer.disabled)
        writer.endNavigation(pan, cancelled: true)
        precondition(writer.viewport.frame == panned)

        let center = CGPoint(x: 400, y: 500)
        let centerMark = panned.paperPoint(center)
        let ticket = writer.ticket
        precondition(press("in") && writer.magnification == 2.5)
        precondition(!writer.request("in", ticket: ticket))
        precondition(writer.viewport.frame.paperPoint(center) == centerMark)
        precondition(press("out") && writer.magnification == 2)
        for _ in 0..<12 { _ = press("in") }
        precondition(writer.magnification == 8 && !press("in"))
        precondition(press("fit") && writer.viewport.frame == viewport.frame)

        let accidental = finger()!
        update(idle: false)
        update()
        precondition(writer.releaseSwipe(accidental, at: left, contact: .finger) == nil)
        let interrupted = navigate()
        writer.sample(interrupted, scale: zoom, offset: left)
        update(idle: false)
        writer.endNavigation(interrupted, cancelled: false)
        precondition(writer.viewport.frame == viewport.frame && !press("in") && finger() == nil)
        precondition(writer.beginNavigation(session: session, contact: .twoFingers) == nil)
        let disabledTicket = writer.ticket
        update()
        precondition(!writer.request("in", ticket: disabledTicket))
        for contact in [WriterViewport<Edit>.Contact.pencil, .other] {
            precondition(writer.beginSwipe(session: session, at: start, contact: contact) == nil)
            precondition(writer.beginNavigation(session: session, contact: contact) == nil)
        }
        precondition(writer.beginNavigation(session: UUID(), contact: .twoFingers) == nil)
        precondition(writer.beginSwipe(session: UUID(), at: start, contact: .finger) == nil)
        update(room: 1)
        precondition(finger() == nil)
        update()
        let pending = finger()!
        update(ink: .needsCommit(Edit(pageID: a, session: session)))
        precondition(finger() == nil)
        update()
        precondition(writer.releaseSwipe(pending, at: left, contact: .finger) == nil)
        update(ink: .saved(Edit(pageID: b, session: session)))
        precondition(finger() == nil)
        update()
        let old = navigate()
        writer.resize(to: CGSize(width: 1000, height: 800))
        writer.sample(old, scale: zoom, offset: left)
        precondition(writer.magnification == 1 && !writer.disabled)
        let last = finger()!
        writer.detach()
        precondition(writer.releaseSwipe(last, at: left, contact: .finger) == nil)
        precondition(!press("in") && finger() == nil && writer.disabled)
        print("PASS writer navigation, focal zoom, pan, fit, controls, cancellation and stale input")
    }
}
