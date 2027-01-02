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

        private var idleAtFit: Bool {
            pencilIdle && navigationIdle && horizontalPanRoom == 0 && viewport.frame.scale == viewport.fitScale
        }

        fileprivate var eligible: Bool {
            guard idleAtFit else { return false }
            switch ink {
            case .saved(nil): return true
            case .saved(let edit?), .needsCommit(let edit): return owns(edit)
            case .blocked: return false
            }
        }

        fileprivate func owns(_ edit: Edit) -> Bool {
            edit.pageID == viewport.pageID && edit.session == session
        }

        private func sameSurface(_ old: Context) -> Bool {
            session == old.session && pages == old.pages &&
            viewport.pageID == old.viewport.pageID && viewport.frame == old.viewport.frame
        }

        fileprivate func matches(_ old: Context) -> Bool {
            eligible && sameSurface(old)
        }

        fileprivate func stillAwaiting(_ old: Context) -> Bool {
            guard idleAtFit, sameSurface(old), case .needsCommit(let edit) = old.ink else { return false }
            switch ink {
            case .blocked: return true // Busy is never proof of success.
            case .needsCommit(let current), .saved(let current?): return owns(current) && current == edit
            case .saved(nil): return false
            }
        }
    }

    struct Token: Equatable {
        fileprivate let id = UUID()
    }

    enum Decision: Equatable {
        case refuse
        case requestCommit(Edit)
        case open(UUID)
        case requestCreation(after: UUID, token: Token)
    }

    private enum Destination {
        case existing(UUID)
        case append
    }

    private enum Phase {
        case tracking(CGPoint)
        case awaitingCommit(Destination)
        case creating
        case published
    }

    private var pending: (token: Token, origin: Context, phase: Phase)?
    private let allowCreation: Bool

    /// Only a host that can acknowledge publication may opt in, once per selection.
    init(allowCreation: Bool = false) {
        self.allowCreation = allowCreation
    }

    /// Admit a direct finger on paper only. A second contact interrupts the first.
    func begin(at point: CGPoint, singleDirectFinger: Bool, in context: Context) -> Token? {
        // A repeated swipe cannot supersede the original save or publication.
        if let current = pending {
            switch current.phase {
            case .creating, .published: return nil
            case .awaitingCommit(.append) where singleDirectFinger && context.stillAwaiting(current.origin):
                return nil
            default: break
            }
        }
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
        guard let current = pending, current.token == token else { return }
        switch current.phase {
        case .tracking, .awaitingCommit: pending = nil
        case .creating, .published: break // Only the publisher knows whether it wrote.
        }
    }

    private var releaseDistance: CGFloat { 64 }

    /// A read-only hint from the same contact that owns release. Never
    /// grant a turn here, even past the 64-point release threshold.
    func preview(_ token: Token, at point: CGPoint, in context: Context) -> (offset: CGFloat, index: Int, ready: Bool)? {
        guard let current = pending, token == current.token,
              case let .tracking(start) = current.phase, context.matches(current.origin),
              context.ink == current.origin.ink, onPaper(point, context.viewport.frame),
              let index = context.pages.firstIndex(of: context.viewport.pageID) else { return nil }
        let dx = point.x - start.x
        guard abs(dx) >= 10, abs(dx) > 2 * abs(point.y - start.y) else { return nil }
        let target = index + (dx < 0 ? 1 : -1)
        guard context.pages.indices.contains(target) ||
                (allowCreation && target == context.pages.endIndex) else { return nil }
        return (min(128, max(-128, dx * 0.85)), target, abs(dx) >= releaseDistance)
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
        guard abs(dx) >= releaseDistance, abs(dx) > 2 * abs(dy),
              let index = pages.firstIndex(of: context.viewport.pageID),
              Set(pages).count == pages.count else { return .refuse }
        let next = index + (dx < 0 ? 1 : -1)
        let destination: Destination
        if pages.indices.contains(next) {
            destination = .existing(pages[next])
        } else if allowCreation && next == pages.endIndex {
            destination = .append
        } else {
            return .refuse
        }
        switch context.ink {
        case .saved:
            return handoff(destination, token: token, in: context)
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
        return handoff(destination, token: token, in: context)
    }

    private func handoff(_ destination: Destination, token: Token, in context: Context) -> Decision {
        switch destination {
        case .existing(let id):
            return .open(id)
        case .append:
            pending = (token, context, .creating)
            return .requestCreation(after: context.viewport.pageID, token: token)
        }
    }

    /// Report false only for a definite refusal. Keep uncertain outcomes blocked.
    func finishCreation(_ token: Token, published: Bool) {
        guard let current = pending, current.token == token, case .creating = current.phase else { return }
        if published {
            pending?.phase = .published
        } else {
            pending = nil
        }
    }

    private func onPaper(_ point: CGPoint, _ frame: PaperViewport.Frame) -> Bool {
        let paper = frame.paperPoint(point)
        return point.x.isFinite && point.y.isFinite &&
            (0...frame.paper.width).contains(paper.x) && (0...frame.paper.height).contains(paper.y)
    }
}
