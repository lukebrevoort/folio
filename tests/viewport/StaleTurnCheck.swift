import Foundation

@main
enum StaleTurnCheck {
    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (a, b, accepted) = try await exercise(root)
        let reopened = try InkNotebook(directory: root)
        try await reopened.resume(blank: Data())
        let first = try await reopened.pages.open(a)
        let second = try await reopened.pages.open(b)
        precondition(reopened.active == a && first.archive == Data([1]) && second.archive == Data([2]))
        print("Left then right accepted once each, archives intact. Stale turns accepted: \(accepted)/8")
        if accepted != 0 { exit(1) }
    }

    @MainActor
    static func exercise(_ root: URL) async throws -> (UUID, UUID, Int) {
        let book = try InkNotebook(directory: root)
        try await book.resume(blank: Data([1]))
        let a = book.active!
        try await book.create(blank: Data([2]))
        let b = book.active!
        try book.select(a)
        func swipe(left: Bool) -> (InkNavigation, InkNavigation.Turn) {
            let viewport = PaperViewport(pageID: book.active!, paper: CGSize(width: 1000, height: 1250),
                                         size: CGSize(width: 405, height: 1200))!
            let nav = InkNavigation(viewport: viewport, notebook: book)
            nav.begin(CGPoint(x: left ? 250 : 100, y: 600), in: book)
            let turn = nav.release(CGPoint(x: left ? 100 : 250, y: 600), in: book)!
            precondition(!nav.trackingFinger && turn.destination == (left ? b : a))
            return (nav, turn)
        }
        var accepted = 0
        for duringLoad in [false, true] {
            for event in ["interrupt", "cancel", "resize", "reselect"] {
                let (nav, turn) = swipe(left: true)
                func invalidate() throws {
                    switch event {
                    case "interrupt": nav.writer.interrupt()
                    case "cancel": nav.cancelFinger()
                    case "resize": nav.writer.resize(to: CGSize(width: 600, height: 800))
                    default:
                        try book.select(b)
                        try book.select(a)
                    }
                }
                if !duringLoad { try invalidate() }
                let changed = try await nav.select(turn, in: book, validate: { bytes in
                    precondition(bytes == Data([2]))
                    if duringLoad { try invalidate() }
                }, stillCurrent: { true })
                print(duringLoad ? "during validation" : "before select", event, "accepted", changed)
                precondition(book.active == (changed ? b : a))
                if changed { accepted += 1; try book.select(a) }
            }
        }
        for left in [true, false] {
            let (nav, turn) = swipe(left: left)
            let changed = try await nav.select(turn, in: book, validate: {
                precondition($0 == Data([left ? 2 : 1]))
            }, stillCurrent: { true })
            let duplicate = try await nav.select(turn, in: book, validate: { _ in preconditionFailure() },
                                                 stillCurrent: { true })
            precondition(changed && !duplicate && book.active == turn.destination)
        }
        return (a, b, accepted)
    }
}
