import Foundation

private typealias Routes = NotebookRoutes
private func id(_ n: Int) -> UUID {
    UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", n))!
}

private func check(_ passed: Bool, _ label: String, line: UInt = #line) {
    precondition(passed, "line \(line): \(label)")
    print("PASS \(label)")
}

// Synthetic saved positions. Only the intended book uses the real original
// notebook in this test. These are not a catalog writer or a mounted canvas.
@MainActor
private final class Owner: NotebookRouteOwner {
    let original: OriginalPageTurns
    var shelf: SavedShelf?
    var requests = 0
    var hold = false
    var waiting: CheckedContinuation<Void, Never>?
    var refuse = false
    var wrongBook = false
    var replay: Routes.Page?
    var observed: Routes.Location?
    var failDecode = false

    init(_ book: InkNotebook) {
        original = OriginalPageTurns(originalID: id(2), writer: book)
        shelf = Self.library(original.savedPage!, recent: id(1))
    }

    static func library(_ page: Routes.Page, recent: UUID) -> SavedShelf {
        .init(visit: UUID(), items: [
            .init(id: id(1), parentID: nil, title: "Field notes", kind: .notebook, pageIDs: [id(11), id(12)]),
            .init(id: id(3), parentID: nil, title: "Studio", kind: .folder, pageIDs: []),
            .init(id: id(2), parentID: id(3), title: "Field notes", kind: .notebook, pageIDs: page.order)
        ], positions: [
            .init(notebookID: id(1), pageID: id(12), reachable: true),
            .init(notebookID: id(2), pageID: page.pageID, reachable: true)
        ], recent: recent)
    }

    var committedLocation: Routes.Location? {
        if let observed { return observed }
        if let shelf { return .library(shelf) }
        return original.savedPage.map(Routes.Location.page)
    }

    func apply(_ request: Routes.Request,
               admitted: @MainActor () -> Bool) async throws -> Routes.Acknowledgment {
        requests += 1
        if hold { await withCheckedContinuation { waiting = $0 } }
        guard admitted(), !refuse else { return .refused }
        switch request {
        case let .openNotebook(_, _, book, page):
            guard book == original.originalID, page == original.writer.active else { return .refused }
            if let replay {
                observed = .page(replay)
                return .selected
            }
            if wrongBook {
                observed = .page(.init(book: id(1), pageID: id(12), session: UUID(),
                                       order: [id(11), id(12)], revision: 0))
                return .selected
            }
            original.writer.renewPaperSession()
            shelf = nil
            return .selected
        case let .returnToLibrary(page):
            shelf = Self.library(page, recent: page.book)
            return .selected
        default:
            return try await original.apply(request, admitted: admitted) { _ in
                if self.failDecode { throw CocoaError(.fileReadCorruptFile) }
            }
        }
    }
}

@main
@MainActor
private struct Check {
    static let start = CGPoint(x: 420, y: 480)
    static let left = CGPoint(x: 336, y: 480)
    static let size = CGSize(width: 800, height: 1000)

    static func contact(_ page: Routes.Page, zoom: Bool = false, pencil: Bool = false) -> Routes.Contact {
        var viewport = PaperViewport(pageID: page.pageID, paper: size, size: size)!
        if zoom {
            let token = viewport.begin()
            viewport.sample(token, scale: 2, offset: CGPoint(x: 50, y: 50))
            viewport.end(token, cancelled: false)
        }
        return .init(displayed: page, viewport: viewport, horizontalPanRoom: 0,
                     singleDirectFinger: true, pencilIdle: !pencil)
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let writer = try InkNotebook(directory: root)
        let neighbor = id(21), source = id(22)
        let file = root.appendingPathComponent("folio-pages/\(neighbor.uuidString).folio-page")
        let witness = root.appendingPathComponent("witness")
        if CommandLine.arguments[1] == "reopen" {
            try await writer.resume(blank: Data())
            let created = UUID(uuidString: try String(contentsOf: witness, encoding: .utf8))!
            let blank = try await writer.pages.open(created)
            let target = try await writer.pages.open(source)
            check(writer.active == created && blank.archive.isEmpty && blank.revision == 0, "fresh process selects saved blank")
            check(OriginalPageTurns(originalID: id(2), writer: writer).savedPage?.order == [neighbor, source, created],
                  "fresh process order is exactly neighbor, source, blank")
            check(try await Set(writer.pages.list()) == [neighbor, source, created], "no unlisted page after reopen")
            check(target.archive == Data([22, 7]) && target.revision == 1, "saved source revision and bytes survived")
            check(try Data(contentsOf: file) == Data(contentsOf: root.appendingPathComponent("before")),
                  "neighbor file byte-identical after reopen")
            return
        }
        try await writer.pages.prepareCreation(id: neighbor, archive: Data([21]))
        try await writer.pages.prepareCreation(id: source, archive: Data([22]))
        try await writer.resume(blank: Data())
        try writer.select(source)
        try Data(contentsOf: file).write(to: root.appendingPathComponent("before"))
        let owner = Owner(writer)
        let routes = Routes(owner: owner)
        let shelf = owner.shelf!
        let payload = try JSONSerialization.data(withJSONObject: shelf.payload!)
        check(try JSONDecoder().decode(SavedShelf.self, from: payload) == shelf, "Exact shelf projection round trips")
        let confused = SavedShelf(visit: shelf.visit, items: shelf.items,
                                  positions: shelf.positions + [shelf.positions[1]], recent: id(2))
        check(confused.payload == nil, "duplicate saved positions rejected")
        let visit = shelf.visit.uuidString
        let target = id(2).uuidString, folder = id(3).uuidString
        func open(_ parent: String, _ page: UUID, _ ticket: String) async -> Routes.Result {
            await routes.openNotebook(visit: ticket, folder: parent, book: target, page: page.uuidString)
        }
        check(await open("", source, visit) == .refused, "root Continue cannot select the other book")
        check(await open(folder, id(12), visit) == .refused, "same-title decoy page rejected")
        check(await open(folder, neighbor, visit) == .refused, "no fallback to Page 1")
        check(await open(folder, source, UUID().uuidString) == .ignored && owner.requests == 0, "stale shelf never reached owner")
        check(await open(folder, source, visit) == .selected, "Studio opens its saved Page 2")
        let first = owner.original.savedPage!
        owner.failDecode = true
        check(await routes.openPage(neighbor, from: first) == .refused && writer.active == source,
              "failed decode keeps Page 2")
        owner.failDecode = false
        check(await routes.openPage(neighbor, from: first) == .selected, "fresh tap selects neighbor")
        let earlier = contact(owner.original.savedPage!)
        let move = routes.begin(at: start, contact: earlier)!
        check(await routes.release(move, at: left, contact: earlier) == .selected && writer.active == source,
              "non-final fitted turn opens existing Page 2")
        check(routes.begin(at: start, contact: contact(first)) == nil, "old visit cannot start a turn after return")
        let live = owner.original.savedPage!
        check(routes.begin(at: start, contact: contact(live, zoom: true)) == nil, "zoom retains pan even at edge")
        check(routes.begin(at: start, contact: contact(live, pencil: true)) == nil, "Pencil contact blocks admission")
        let finger = contact(live)
        let mixed = routes.begin(at: start, contact: finger)!
        check(await routes.release(mixed, at: left, contact: contact(live, pencil: true)) == .ignored,
              "Pencil at release cancels a finger turn")
        let cancelled = routes.begin(at: start, contact: finger)!
        routes.interrupt()
        check(await routes.release(cancelled, at: left, contact: finger) == .ignored, "transient conflict latches cancellation")
        let beforeEdit = routes.begin(at: start, contact: finger)!
        let old = writer.pages.replace(Data([22, 6]), on: source)!
        let current = writer.pages.replace(Data([22, 7]), on: source)!
        check(try await !writer.pages.persist(old), "stale save refused by real writer")
        check(routes.begin(at: start, contact: finger) == nil, "pending save cannot start another swipe")
        check(await routes.returnToLibrary(from: live) == .ignored, "unsaved page cannot be left")
        check(try await writer.pages.persist(current), "fresh save confirmed")
        check(await routes.release(beforeEdit, at: left, contact: finger) != .selected &&
              owner.original.savedPage?.order == [neighbor, source], "ack alone does not create")
        let saved = owner.original.savedPage!
        let ready = contact(saved)
        owner.refuse = true
        let declined = routes.begin(at: start, contact: ready)!
        check(await routes.release(declined, at: left, contact: ready) == .refused, "refusal keeps current selection")
        owner.refuse = false
        // The writer suspends before its last check. Even if the host omits
        // interrupt(), a conflicting second begin must invalidate this turn.
        func delayed(_ next: Routes.Contact, cancel: Bool = false) async -> Routes.Result {
            owner.hold = true
            owner.waiting = nil
            let token = routes.begin(at: start, contact: ready)!
            let pending = Task { await routes.release(token, at: left, contact: ready) }
            for _ in 0..<2_000 {
                if owner.waiting != nil { break }
                await Task.yield()
            }
            precondition(owner.waiting != nil, "expected a suspended writer")
            precondition(routes.begin(at: start, contact: next) == nil)
            let back = await routes.returnToLibrary(from: saved)
            precondition(back == .ignored, "Library raced a suspended turn")
            if cancel { routes.interrupt() }
            owner.hold = false
            owner.waiting!.resume()
            let outcome = await pending.value
            let duplicate = await routes.release(token, at: left, contact: ready)
            precondition(duplicate == .ignored, "replayed release was accepted")
            return outcome
        }
        check(await delayed(ready, cancel: true) == .refused, "canceled after lift, no publication")
        var resized = ready.viewport
        resized.resize(to: CGSize(width: 1000, height: 800))
        let conflicts: [(String, Routes.Contact)] = [
            ("Pencil", contact(saved, pencil: true)),
            ("zoom", contact(saved, zoom: true)),
            ("pan", .init(displayed: saved, viewport: ready.viewport, horizontalPanRoom: 4,
                          singleDirectFinger: true, pencilIdle: true)),
            ("mixed", .init(displayed: saved, viewport: ready.viewport, horizontalPanRoom: 0,
                            singleDirectFinger: false, pencilIdle: true)),
            ("layout", .init(displayed: saved, viewport: resized, horizontalPanRoom: 0,
                             singleDirectFinger: true, pencilIdle: true))
        ]
        for (name, conflict) in conflicts {
            check(await delayed(conflict) == .refused && owner.original.savedPage == saved,
                  "\(name) after lift prevents publication")
        }
        check(try await Set(writer.pages.list()) == [neighbor, source], "no extra archives before fresh gesture")
        check(await delayed(ready) == .selected, "matching repeat leaves one fresh fitted turn")
        check(!routes.needsRecovery, "duplicate releases and attempted Library overlap were inert")
        let added = owner.original.savedPage!
        check(added.order == [neighbor, source, added.pageID] && added.revision == 0 &&
              writer.pages.snapshot(for: added.pageID)?.archive == Data(), "exactly one blank after source")
        check(await routes.returnToLibrary(from: added) == .selected, "return shows current saved position")
        check(await open(folder, source, visit) == .ignored, "old cover cannot change the fresh shelf")
        let recent = owner.shelf!.visit.uuidString
        check(await open("invalid", added.pageID, recent) == .refused, "invalid folder is not root")
        check(await open("", added.pageID, recent) == .selected, "Continue resumes the right nested notebook and page")
        try added.pageID.uuidString.write(to: witness, atomically: true, encoding: .utf8)
        check(await routes.returnToLibrary(from: owner.original.savedPage!) == .selected, "re-enter Library")
        // A recycled visit would let a stale page tap target a new activation.
        let replay = Owner(writer)
        replay.shelf = nil
        let prior = replay.original.savedPage!
        let held = Routes(owner: replay)
        check(await held.returnToLibrary(from: prior) == .selected, "saved visit retired into Library")
        replay.replay = prior
        let recycled = await held.openNotebook(visit: replay.shelf!.visit.uuidString, folder: folder,
                                               book: target, page: prior.pageID.uuidString)
        check(recycled == .reconcile && held.needsRecovery, "reused page visit cannot restore obsolete controls")
        check(await held.openPage(neighbor, from: prior) == .ignored, "old tap cannot reach a recycled owner")
        owner.wrongBook = true
        check(await open("", added.pageID, owner.shelf!.visit.uuidString) == .reconcile && routes.needsRecovery,
              "wrong-book acknowledgment quarantined")
    }
}
