import Foundation

/// One instance per mounted selection. The existing canvas supplies absolute scroll samples.
@MainActor
final class WriterViewport<Edit: PageSwipeEdit> {
    typealias Swipe = PageSwipe<Edit>
    enum Contact { case finger, twoFingers, pencil, other }

    private let swipe = Swipe()
    private var finger: Swipe.Token?
    private var navigation: PaperViewport.Interaction?
    private var context: Swipe.Context
    private var mounted = true
    private(set) var ticket = UUID().uuidString

    init(context: Swipe.Context) {
        self.context = context
        self.context.viewport.detach()
    }

    var viewport: PaperViewport { context.viewport }
    var magnification: CGFloat { viewport.frame.scale / viewport.fitScale }
    var disabled: Bool { !ready || finger != nil || navigation != nil }
    private var ready: Bool { mounted && context.pencilIdle && context.navigationIdle }

    /// Call on Pencil down, settling, external navigation or fresh save state.
    func update(session: UUID, pencilIdle: Bool, navigationIdle: Bool,
                ink: Swipe.Ink, horizontalPanRoom: CGFloat) {
        guard mounted, session == context.session else { return }
        if pencilIdle != context.pencilIdle || navigationIdle != context.navigationIdle ||
            (finger != nil && (context.ink != ink || horizontalPanRoom != 0)) {
            interrupt()
        }
        context.pencilIdle = pencilIdle
        context.navigationIdle = navigationIdle
        context.ink = ink
        context.horizontalPanRoom = horizontalPanRoom
    }

    func interrupt() {
        if let finger { swipe.cancel(finger) }
        finger = nil
        context.viewport.detach()
        navigation = nil
        ticket = UUID().uuidString
    }

    func detach() {
        interrupt()
        mounted = false
    }

    func resize(to size: CGSize) {
        guard mounted, size != viewport.frame.size else { return }
        interrupt()
        context.viewport.resize(to: size)
    }

    /// Exact sends the ticket rendered with the control. Never queue stale presses.
    func request(_ command: String, ticket: String) -> Bool {
        guard !disabled, ticket == self.ticket else { return false }
        let frame = viewport.frame
        let step: CGFloat = 1.25
        let scale: CGFloat
        switch command {
        case "in" where frame.scale < viewport.maximumScale:
            scale = min(viewport.maximumScale, frame.scale * step)
        case "out" where frame.scale > viewport.fitScale:
            // Compare before division. Allow only a few rounding steps after repeated zooms.
            let boundary = viewport.fitScale * step
            scale = frame.scale <= boundary + 4 * boundary.ulp ? viewport.fitScale : frame.scale / step
        case "fit" where frame.scale > viewport.fitScale:
            context.viewport.reset()
            self.ticket = UUID().uuidString
            return true
        default: return false
        }
        let center = CGPoint(x: frame.size.width / 2, y: frame.size.height / 2)
        let anchor = frame.paperPoint(center)
        let token = context.viewport.begin()
        context.viewport.sample(token, scale: scale, offset: CGPoint(
            x: anchor.x * scale - center.x, y: anchor.y * scale - center.y))
        context.viewport.end(token, cancelled: false)
        self.ticket = UUID().uuidString
        return true
    }

    /// No save request path here. A fresh gesture is required after unsaved ink settles.
    func beginSwipe(session: UUID, at point: CGPoint, contact: Contact) -> Swipe.Token? {
        guard mounted, context.session == session, navigation == nil else { return nil }
        guard !disabled, contact == .finger, case .saved = context.ink else {
            interrupt()
            return nil
        }
        finger = swipe.begin(at: point, singleDirectFinger: true, in: context)
        if finger != nil { ticket = UUID().uuidString }
        return finger
    }

    func releaseSwipe(_ token: Swipe.Token, at point: CGPoint, contact: Contact) -> UUID? {
        guard token == finger else { return nil }
        finger = nil
        ticket = UUID().uuidString
        let decision = swipe.release(token, at: point, singleDirectFinger: contact == .finger, in: context)
        if case .open(let page) = decision { return page }
        return nil
    }

    /// Share one token across simultaneous native drag and zoom, including deceleration.
    func beginNavigation(session: UUID, contact: Contact) -> PaperViewport.Interaction? {
        guard mounted, context.session == session else { return nil }
        let zoomedPan = contact == .finger && viewport.frame.scale > viewport.fitScale
        guard ready, contact == .twoFingers || zoomedPan else {
            interrupt()
            return nil
        }
        if let navigation { return navigation }
        interrupt()
        navigation = context.viewport.begin()
        return navigation
    }

    func sample(_ token: PaperViewport.Interaction, scale: CGFloat, offset: CGPoint) {
        guard token == navigation else { return }
        context.viewport.sample(token, scale: scale, offset: offset)
    }

    func endNavigation(_ token: PaperViewport.Interaction, cancelled: Bool) {
        guard token == navigation else { return }
        context.viewport.end(token, cancelled: cancelled)
        navigation = nil
        ticket = UUID().uuidString
    }
}
