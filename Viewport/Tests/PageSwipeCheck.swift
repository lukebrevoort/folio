import Foundation

@main
enum PageSwipeCheck {
    @MainActor
    static func main() {
        typealias Swipe = PageSwipe<UUID>
        let a = UUID(), b = UUID(), c = UUID(), edit = UUID()
        let size = CGSize(width: 800, height: 1000)
        let base = Swipe.Context(session: UUID(), pages: [a, b, c],
                                 viewport: PaperViewport(pageID: b, paper: size, size: size)!,
                                 ink: .saved(nil), pencilIdle: true, navigationIdle: true, horizontalPanRoom: 0)
        let start = CGPoint(x: 400, y: 500)
        let left = CGPoint(x: 300, y: 500)
        let swipe = Swipe()
        var checks = 0
        func expect(_ actual: Swipe.Decision, _ expected: Swipe.Decision) {
            precondition(actual == expected, "got \(actual), expected \(expected)")
            checks += 1
        }
        func begin(_ context: Swipe.Context) -> Swipe.Token {
            swipe.begin(at: start, singleDirectFinger: true, in: context)!
        }
        func release(_ token: Swipe.Token, _ context: Swipe.Context, _ end: CGPoint) -> Swipe.Decision {
            swipe.release(token, at: end, singleDirectFinger: true, in: context)
        }

        for (x, y, expected): (CGFloat, CGFloat, Swipe.Decision) in [
            (-64, 0, .open(c)), (64, 0, .open(a)), (-63.99, 0, .refuse), (0, 0, .refuse),
            (64, 32, .refuse), (-64, -31.99, .open(c)), (90, -90, .refuse), (0, 300, .refuse),
            (-400, 0, .open(c)), (400, 0, .open(a)), (401, 0, .refuse), (-401, 0, .refuse),
            (.nan, 0, .refuse), (0, .infinity, .refuse), (.greatestFiniteMagnitude, 0, .refuse)
        ] {
            let token = begin(base)
            expect(release(token, base, CGPoint(x: start.x + x, y: start.y + y)), expected)
            expect(release(token, base, left), .refuse)
        }
        for pages in [[], [b], [a, c], [a, b, b], [a, a, b]] {
            var context = base
            context.pages = pages
            expect(release(begin(context), context, left), .refuse)
        }
        var first = base
        first.pages = [b, c]
        expect(release(begin(first), first, CGPoint(x: 500, y: 500)), .refuse)
        expect(release(begin(first), first, left), .open(c))
        var last = base
        last.pages = [a, b]
        expect(release(begin(last), last, left), .refuse)

        var zoom = base
        let pinch = zoom.viewport.begin()
        zoom.viewport.sample(pinch, scale: 1.01, offset: .zero)
        zoom.viewport.end(pinch, cancelled: false)
        var pan = base, pencil = base, busy = base, blocked = base
        pan.horizontalPanRoom = 0.01
        pencil.pencilIdle = false
        busy.navigationIdle = false
        blocked.ink = .blocked
        for context in [zoom, pan, pencil, busy, blocked] {
            precondition(swipe.begin(at: start, singleDirectFinger: true, in: context) == nil)
            expect(release(begin(base), context, left), .refuse)
        }
        var wide = base
        wide.viewport.resize(to: CGSize(width: 1400, height: 1000))
        precondition(swipe.begin(at: .zero, singleDirectFinger: true, in: wide) == nil)
        expect(release(begin(wide), wide, CGPoint(x: 301, y: 500)), .open(c))
        precondition(swipe.begin(at: start, singleDirectFinger: false, in: base) == nil)
        let interrupted = begin(base)
        precondition(swipe.begin(at: start, singleDirectFinger: false, in: base) == nil)
        expect(release(interrupted, base, left), .refuse)
        expect(swipe.release(begin(base), at: left, singleDirectFinger: false, in: base), .refuse)
        let cancelled = begin(base)
        swipe.cancel(cancelled)
        expect(release(cancelled, base, left), .refuse)

        var dirty = base, saved = base
        dirty.ink = .needsCommit(edit)
        saved.ink = .saved(edit)
        func request() -> Swipe.Token {
            let token = begin(dirty)
            expect(release(token, dirty, left), .requestCommit(edit))
            expect(release(token, dirty, left), .refuse)
            return token
        }
        let abandoned = request()
        swipe.cancel(abandoned)
        expect(swipe.complete(abandoned, committed: edit, in: saved), .refuse)
        let active = request()
        swipe.cancel(abandoned)
        expect(swipe.complete(abandoned, committed: edit, in: saved), .refuse)
        expect(swipe.complete(active, committed: edit, in: saved), .open(c))
        expect(swipe.complete(active, committed: edit, in: saved), .refuse)
        for result: UUID? in [nil, UUID()] {
            let token = request()
            expect(swipe.complete(token, committed: result, in: saved), .refuse)
            expect(swipe.complete(token, committed: edit, in: saved), .refuse)
        }
        var session = saved, page = saved, reordered = saved, newer = saved
        session.session = UUID()
        page.viewport = PaperViewport(pageID: a, paper: size, size: size)!
        reordered.pages = [c, b, a]
        newer.ink = .saved(UUID())
        for var changed in [session, page, reordered, wide] {
            changed.ink = .saved(nil)
            expect(release(begin(base), changed, left), .refuse)
        }
        for var changed in [wide, zoom, pencil, busy, pan] {
            changed.ink = .saved(edit)
            let token = request()
            expect(swipe.complete(token, committed: edit, in: changed), .refuse)
            expect(swipe.complete(token, committed: edit, in: saved), .refuse)
        }
        var newerDraft = dirty
        newerDraft.ink = .needsCommit(UUID())
        expect(release(begin(dirty), newerDraft, left), .refuse)
        expect(release(begin(dirty), saved, left), .refuse)
        for context in [session, page, reordered, newer, dirty, newerDraft, blocked] {
            let token = request()
            expect(swipe.complete(token, committed: edit, in: context), .refuse)
            expect(swipe.complete(token, committed: edit, in: saved), .refuse)
        }
        print("PASS \(checks) page swipe decisions")
    }
}
