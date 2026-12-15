import Foundation

private struct FinalEdit: PageSwipeEdit {
    let pageID, session: UUID
    let revision: Int
}

@main
enum FinalPageSwipeCheck {
    @MainActor
    static func main() {
        typealias Swipe = PageSwipe<FinalEdit>
        let neighbor = UUID(), source = UUID(), session = UUID()
        let size = CGSize(width: 800, height: 1000)
        let start = CGPoint(x: 400, y: 500), left = CGPoint(x: 320, y: 500)
        let edit = FinalEdit(pageID: source, session: session, revision: 5)
        let dirty = Swipe.Context(session: session, pages: [neighbor, source],
                                  viewport: PaperViewport(pageID: source, paper: size, size: size)!,
                                  ink: .needsCommit(edit), pencilIdle: true, navigationIdle: true,
                                  horizontalPanRoom: 0)
        var saved = dirty, blocked = dirty
        saved.ink = .saved(edit)
        blocked.ink = .blocked
        let swipe = Swipe(allowCreation: true)
        func begin(_ context: Swipe.Context) -> Swipe.Token? {
            swipe.begin(at: start, singleDirectFinger: true, in: context)
        }
        func release(_ token: Swipe.Token, _ context: Swipe.Context) -> Swipe.Decision {
            swipe.release(token, at: left, singleDirectFinger: true, in: context)
        }
        func requestSave() -> Swipe.Token {
            let token = begin(dirty)!
            precondition(release(token, dirty) == .requestCommit(edit))
            return token
        }

        // A failed save cannot be revived by a later success or cancel a fresh request.
        let failed = requestSave()
        precondition(swipe.complete(failed, committed: nil, in: blocked) == .refuse)
        precondition(begin(blocked) == nil)
        let fresh = requestSave()
        precondition(swipe.complete(failed, committed: edit, in: saved) == .refuse)
        for _ in 0..<32 {
            precondition(begin(blocked) == nil && begin(dirty) == nil && begin(saved) == nil)
            precondition(release(fresh, dirty) == .refuse)
        }
        let creation = swipe.complete(fresh, committed: edit, in: saved)
        precondition(creation == .requestCreation(after: source, token: fresh))
        precondition(swipe.complete(fresh, committed: edit, in: saved) == .refuse)

        // Even a cancellation or a reply for another token cannot unlock an in-flight append.
        swipe.cancel(fresh)
        swipe.finishCreation(failed, published: false)
        precondition(begin(saved) == nil)
        swipe.finishCreation(fresh, published: false)
        let retry = begin(saved)!
        let accepted = release(retry, saved)
        precondition(accepted == .requestCreation(after: source, token: retry))
        swipe.finishCreation(fresh, published: false)
        for _ in 0..<32 {
            precondition(begin(saved) == nil && release(retry, saved) == .refuse)
        }
        swipe.finishCreation(retry, published: true)
        swipe.finishCreation(retry, published: false)
        precondition(begin(saved) == nil)
        print("PASS save refusal, fresh retry, rapid repeats, creation refusal, and terminal replies")

        // Reject stale save proofs and preserve the current owner on a changed selection.
        let another = Swipe(allowCreation: true)
        func forward(_ context: Swipe.Context) -> (Swipe.Token, Swipe.Decision) {
            let token = another.begin(at: start, singleDirectFinger: true, in: context)!
            return (token, another.release(token, at: left, singleDirectFinger: true, in: context))
        }
        var reordered = saved, newer = saved, remounted = saved, zoomed = saved
        reordered.pages.reverse()
        newer.ink = .saved(FinalEdit(pageID: source, session: session, revision: 6))
        remounted.session = UUID()
        remounted.ink = .saved(nil)
        let pan = zoomed.viewport.begin()
        zoomed.viewport.sample(pan, scale: 2, offset: CGPoint(x: 60, y: 0))
        zoomed.viewport.end(pan, cancelled: false)
        precondition(another.begin(at: start, singleDirectFinger: true, in: zoomed) == nil)
        // A receipt that arrives during tracking belongs only to the captured
        // final-page append. It cannot be supplied again after lift.
        let held = Swipe(allowCreation: true)
        func contact() -> Swipe.Token { held.begin(at: start, singleDirectFinger: true, in: dirty)! }
        func lift(_ token: Swipe.Token, _ context: Swipe.Context, _ receipt: FinalEdit?) -> Swipe.Decision {
            held.release(token, at: left, singleDirectFinger: true, in: context, committedWhileTracking: receipt)
        }
        precondition(lift(contact(), saved, nil) == .refuse)
        precondition(lift(contact(), saved, .init(pageID: source, session: session, revision: 6)) == .refuse)
        for stale in [reordered, newer, remounted, zoomed, blocked, dirty] {
            let old = contact()
            precondition(lift(old, stale, edit) == .refuse)
            precondition(lift(old, saved, edit) == .refuse)
        }
        let tracking = contact()
        precondition(lift(tracking, saved, edit) == .requestCreation(after: source, token: tracking))
        precondition(lift(tracking, saved, edit) == .refuse)
        precondition(held.complete(tracking, committed: edit, in: saved) == .refuse)
        precondition(held.pendingAppend(tracking))
        print("PASS exact tracking receipt once, mismatched proof, stale state and duplicate acknowledgment refused")

        for stale in [reordered, newer, remounted, zoomed, blocked] {
            let (token, request) = forward(dirty)
            precondition(request == .requestCommit(edit))
            precondition(another.complete(token, committed: edit, in: stale) == .refuse)
            precondition(another.complete(token, committed: edit, in: saved) == .refuse)
        }
        // A transient interruption during the save must retire the old request,
        // even if all identifiers return before the original callback arrives.
        for changed in [reordered, newer, remounted, zoomed] {
            let (token, request) = forward(dirty)
            precondition(request == .requestCommit(edit))
            precondition(another.begin(at: start, singleDirectFinger: true, in: changed) == nil)
            precondition(another.complete(token, committed: edit, in: saved) == .refuse)
        }
        for ids in [[neighbor], [neighbor, neighbor, source], [source, source]] {
            var malformed = saved
            malformed.pages = ids
            precondition(forward(malformed).1 == .refuse)
        }
        precondition(forward(reordered).1 == .open(neighbor))
        var single = saved
        single.pages = [source]
        single.ink = .saved(nil)
        let (token, decision) = forward(single)
        precondition(decision == .requestCreation(after: source, token: token))
        print("PASS stale ownership, zoomed pan exclusion, existing neighbor, and clean single page")
    }
}
