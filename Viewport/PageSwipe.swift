import Foundation

/// Capture the session when creating the edit. Derive pageID from the original save edit.
protocol PageSwipeEdit: Equatable {
    var pageID: UUID { get }
    var session: UUID { get }
}

/// One owner per mounted writing surface.
@MainActor
final class PageSwipe<Edit: PageSwipeEdit> {
    enum Ink: Equatable {
        case saved(Edit?) // latest acknowledged edit, nil for a freshly opened page
        case needsCommit(Edit)
        case blocked // failed, unknown or busy
    }

    struct Context {
        var session: UUID // fresh for every selection, even A → B → A
        var pages: [UUID]
        var viewport: PaperViewport
        var ink: Ink
        var pencilIdle: Bool
        var navigationIdle: Bool
        var horizontalPanRoom: CGFloat

        fileprivate var eligible: Bool {
            guard pencilIdle, navigationIdle, horizontalPanRoom == 0,
                  viewport.frame.scale == viewport.fitScale else { return false }
            switch ink {
            case .saved(nil): return true
            case .saved(let edit?), .needsCommit(let edit): return owns(edit)
            case .blocked: return false
            }
        }

        fileprivate func owns(_ edit: Edit) -> Bool {
            edit.pageID == viewport.pageID && edit.session == session
        }

        fileprivate func matches(_ old: Context) -> Bool {
            eligible && session == old.session && pages == old.pages &&
            viewport.pageID == old.viewport.pageID && viewport.frame == old.viewport.frame
        }
    }

    struct Token: Equatable {
        fileprivate let id = UUID()
    }

    enum Decision: Equatable {
        case refuse
        case requestCommit(Edit)
        case open(UUID)
    }

    private enum Phase {
        case tracking(CGPoint)
        case awaitingCommit(UUID)
    }

    private var pending: (token: Token, origin: Context, phase: Phase)?

    /// Admit a direct finger on paper only. A second contact interrupts the first.
    func begin(at point: CGPoint, singleDirectFinger: Bool, in context: Context) -> Token? {
        guard pending == nil, singleDirectFinger, context.eligible,
              onPaper(point, context.viewport.frame) else {
            pending = nil
            return nil
        }
        let token = Token()
        pending = (token, context, .tracking(point))
        return token
    }

    /// Latch any interruption, including a brief pinch that returns to fit before release.
    func cancel(_ token: Token) {
        if pending?.token == token { pending = nil }
    }

    func release(_ token: Token, at point: CGPoint, singleDirectFinger: Bool,
                 in context: Context) -> Decision {
        guard let current = pending, token == current.token,
              case let .tracking(start) = current.phase else { return .refuse }
        pending = nil
        guard singleDirectFinger, context.matches(current.origin), context.ink == current.origin.ink,
              onPaper(point, context.viewport.frame) else { return .refuse }

        let dx = point.x - start.x
        let dy = point.y - start.y
        let pages = context.pages
        guard abs(dx) >= 64, abs(dx) > 2 * abs(dy),
              let index = pages.firstIndex(of: context.viewport.pageID),
              Set(pages).count == pages.count else { return .refuse }
        let next = index + (dx < 0 ? 1 : -1)
        guard pages.indices.contains(next) else { return .refuse }
        let destination = pages[next]
        switch context.ink {
        case .saved:
            return .open(destination)
        case .needsCommit(let edit):
            pending = (token, context, .awaitingCommit(destination))
            return .requestCommit(edit)
        case .blocked:
            return .refuse
        }
    }

    /// Pass nil for failure. A terminal result consumes this request even on refusal.
    func complete(_ token: Token, committed: Edit?, in context: Context) -> Decision {
        guard let current = pending, token == current.token,
              case let .awaitingCommit(destination) = current.phase else { return .refuse }
        pending = nil
        guard case let .needsCommit(edit) = current.origin.ink,
              let committed, context.owns(committed), committed == edit,
              context.ink == .saved(edit), context.matches(current.origin) else { return .refuse }
        return .open(destination)
    }

    private func onPaper(_ point: CGPoint, _ frame: PaperViewport.Frame) -> Bool {
        let paper = frame.paperPoint(point)
        return point.x.isFinite && point.y.isFinite &&
            (0...frame.paper.width).contains(paper.x) && (0...frame.paper.height).contains(paper.y)
    }
}
