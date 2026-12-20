import Foundation

private typealias Navigation = NotebookNavigation
private typealias Swipe = Navigation.Swipe
private let start = CGPoint(x: 400, y: 500)
private let left = CGPoint(x: 320, y: 500)

private func expect(_ result: Navigation.Reply, _ value: Navigation.Reply, line: UInt = #line) {
    precondition(result == value, "line \(line): got \(result), wanted \(value)")
}

@MainActor
private final class Fixture {
    enum SaveMode { case success, refuse, wrongReceipt, hold }
    final class Writes {
        var count = 0
        var loseReplyAt: Int?
        var trace: [Data]?
        func write(_ data: Data, to url: URL) throws {
            try data.write(to: url, options: .atomic)
            trace?.append(data)
            count += 1
            if loseReplyAt == count { throw CocoaError(.fileWriteUnknown) }
        }
    }

    let book: InkNotebook
    let writes: Writes
    let neighbor, source: UUID
    var live: Swipe.Context
    var saveMode: SaveMode = .success
    var saves = 0
    var waiting: CheckedContinuation<Void, Never>?
    var failDecode = false

    init(_ root: URL) async throws {
        let writes = Writes()
        let book = try InkNotebook(directory: root, writeIndex: writes.write)
        try await book.resume(blank: Data())
        let a = book.active!
        let first = book.pages.replace(Data([1]), on: a)!
        let stored = try await book.pages.persist(first)
        precondition(stored)
        try await book.create(blank: Data())
        let b = book.active!
        let size = CGSize(width: 800, height: 1000)
        self.book = book
        self.writes = writes
        neighbor = a
        source = b
        live = Swipe.Context(session: UUID(), pages: [a, b],
                             viewport: PaperViewport(pageID: b, paper: size, size: size)!,
                             ink: .saved(nil), pencilIdle: true, navigationIdle: true, horizontalPanRoom: 0)
        writes.count = 0
    }

    func navigation() -> Navigation { makeOwner()! }

    func makeOwner(replaying previous: Navigation.Edit? = nil) -> Navigation? {
        Navigation(current: { (self.book, self.live) }, save: { edit in
            self.saves += 1
            if self.saveMode == .refuse { return nil }
            if self.saveMode == .hold {
                await withCheckedContinuation { self.waiting = $0 }
            }
            guard try await self.book.pages.persist(edit.original) else { return nil }
            self.live.ink = .saved(edit)
            if self.saveMode == .wrongReceipt { return Navigation.Edit(original: edit.original, session: UUID()) }
            return previous ?? edit
        }, decode: { _ in
            if self.failDecode { throw CocoaError(.fileReadCorruptFile) }
        })
    }

    func draft() {
        let original = book.pages.replace(Data([2, 3]), on: source)!
        live.ink = .needsCommit(Navigation.Edit(original: original, session: live.session))
    }

    func resume() {
        waiting!.resume()
        waiting = nil
    }

    func waitForSave() async {
        for _ in 0..<10_000 {
            if waiting != nil { return }
            await Task.yield()
        }
        preconditionFailure("save was never requested")
    }

    func files() throws -> [String: Data] {
        let root = book.paperDirectory
        var result = ["index": try Data(contentsOf: root.appendingPathComponent("folio-notebook.plist"))]
        let urls = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("folio-pages"),
                                                                includingPropertiesForKeys: nil)
        for file in urls where file.pathExtension == "folio-page" {
            result[file.deletingPathExtension().lastPathComponent] = try Data(contentsOf: file)
        }
        return result
    }
}

@MainActor @main
private enum NavigationCheck {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[2])
        if CommandLine.arguments[1] == "verify" {
            let ids = try JSONDecoder().decode([UUID].self, from: Data(contentsOf: root.appendingPathComponent("expected")))
            let book = try InkNotebook(directory: root.appendingPathComponent("creation"))
            try await book.resume(blank: Data())
            let rows = book.state(saving: false)["pages"] as! [[String: String]]
            let physical = try await book.pages.list()
            precondition(rows.map { $0["id"]! } == ids.map(\.uuidString) && book.active == ids[2])
            precondition(ids.count == 3 && Set(ids).count == 3 && Set(physical) == Set(ids))
            for (i, bytes) in [Data([1]), Data([2, 3]), Data()].enumerated() {
                let page = try await book.pages.open(ids[i])
                precondition(!page.pending && page.archive == bytes && page.revision == (i == 2 ? 0 : 1))
            }
            for (name, count, active) in [("lost-select", 2, 0), ("lost-reserve", 2, 1), ("lost-append", 3, 2)] {
                let other = try InkNotebook(directory: root.appendingPathComponent(name))
                try await other.resume(blank: Data())
                let order = (other.state(saving: false)["pages"] as! [[String: String]]).map { $0["id"]! }
                precondition(Set(order).count == count && order.count == count && other.active?.uuidString == order[active])
            }
            print("PASS new process, lost replies, exact ordered IDs, active blank and original archives with revisions 1/1/0")
            return
        }
        if CommandLine.arguments[1] != "saving-swipe" {
            try await previousVisit(root.appendingPathComponent("previous-visit"))
            if CommandLine.arguments[1] == "previous-visit" { return }
        }
        try await savingSwipe(root.appendingPathComponent("saving-swipe"))
        if CommandLine.arguments[1] == "saving-swipe" { return }
        try await creation(root)
        try await thumbnail(root)
        try await coldThumbnail(root)
        try await interruption(root)
        try await uncertainty(root)
        try await overlap(root)
    }

    static func begin(_ nav: Navigation) -> Swipe.Token {
        nav.begin(at: start, singleDirectFinger: true)!
    }

    static func creation(_ root: URL) async throws {
        let f = try await Fixture(root.appendingPathComponent("creation"))
        let nav = f.navigation()
        let pan = f.live.viewport.begin()
        f.live.viewport.sample(pan, scale: 2, offset: CGPoint(x: 60, y: 0))
        f.live.viewport.end(pan, cancelled: false)
        let frame = f.live.viewport.frame
        precondition(nav.begin(at: start, singleDirectFinger: true) == nil && f.live.viewport.frame == frame)
        f.live.viewport.reset()
        f.draft()
        let before = try f.files()
        f.saveMode = .refuse
        let failed = begin(nav)
        expect(await nav.release(failed, at: left, singleDirectFinger: true), .refused(.save))
        let refused = try f.files()
        precondition(before == refused && f.book.active == f.source && f.book.pages.pendingPageIDs == [f.source])
        f.saveMode = .hold
        let fresh = begin(nav)
        let task = Task { await nav.release(fresh, at: left, singleDirectFinger: true) }
        await f.waitForSave()
        precondition(nav.busy && nav.presentPages() == nil)
        for _ in 0..<256 {
            precondition(nav.begin(at: start, singleDirectFinger: true) == nil)
            expect(await nav.release(failed, at: left, singleDirectFinger: true), .ignored)
            expect(await nav.release(fresh, at: left, singleDirectFinger: true), .ignored)
        }
        f.resume()
        let reply = await task.value
        let added = f.book.active!
        expect(reply, .selected(added))
        precondition(!nav.busy && f.saves == 2 && f.writes.count == 2 && !f.live.pages.contains(added))
        let after = try f.files()
        precondition(after.count == 4 && before[f.neighbor.uuidString] == after[f.neighbor.uuidString])
        precondition(nav.begin(at: start, singleDirectFinger: true) == nil)
        try JSONEncoder().encode([f.neighbor, f.source, added]).write(to: root.appendingPathComponent("expected"))
        print("PASS zoom exclusion, failed save, fresh retry, 256 overlapping rounds, one reservation and one publication")
    }

    // A save can succeed after its initiating gesture is canceled. No later
    // contact begun while that save was in flight inherits the acknowledgment.
    static func savingSwipe(_ directory: URL) async throws {
        let (ids, files) = try await interruptedAppend(directory)
        try await checkReopen(directory, ids, files, source: Data([2, 3]), revision: 1)
        print("PASS new writer in the same process, exact order, selected blank and original archives at revisions 1/1/0")
    }

    // The original writer has gone out of scope. Open a new one here.
    static func checkReopen(_ directory: URL, _ ids: [UUID], _ files: [String: Data],
                            source: Data, revision: UInt64) async throws {
        let book = try InkNotebook(directory: directory)
        try await book.resume(blank: Data())
        let rows = book.state(saving: false)["pages"] as! [[String: String]]
        let physical = try await book.pages.list()
        precondition(rows.map { $0["id"]! } == ids.map(\.uuidString) && book.active == ids[2])
        precondition(physical.count == 3 && Set(physical) == Set(ids))
        let index = try Data(contentsOf: directory.appendingPathComponent("folio-notebook.plist"))
        precondition(index == files["index"])
        for (i, bytes) in [Data([1]), source, Data()].enumerated() {
            let page = try await book.pages.open(ids[i])
            precondition(!page.pending && page.archive == bytes && page.revision == [1, revision, 0][i])
            let file = directory.appendingPathComponent("folio-pages").appendingPathComponent(ids[i].uuidString + ".folio-page")
            let stored = try Data(contentsOf: file)
            precondition(stored == files[ids[i].uuidString])
        }
    }

    static func interruptedAppend(_ directory: URL) async throws -> ([UUID], [String: Data]) {
        let f = try await Fixture(directory)
        let nav = f.navigation()
        func lift(_ token: Swipe.Token) async -> Navigation.Reply {
            await nav.release(token, at: left, singleDirectFinger: true)
        }
        f.writes.trace = []
        f.draft()
        let original = try f.files()
        f.saveMode = .refuse
        let failed = begin(nav)
        expect(await lift(failed), .refused(.save))
        let refused = try f.files()
        precondition(refused == original && f.writes.count == 0 && f.book.pages.pendingPageIDs == [f.source])
        print("PASS refused save leaves files unchanged and reserves no page")

        f.saveMode = .hold
        guard case .needsCommit(let draft) = f.live.ink else { preconditionFailure("missing draft") }
        let requesting = begin(nav)
        let response = Task { await nav.release(requesting, at: left, singleDirectFinger: true) }
        await f.waitForSave()
        precondition(nav.busy && f.book.active == f.source)
        f.live.ink = .blocked
        precondition(nav.begin(at: start, singleDirectFinger: true) == nil)
        nav.interrupt()
        // Even if the draft is visible again, the original save is still in flight.
        f.live.ink = .needsCommit(draft)
        precondition(nav.busy && nav.begin(at: start, singleDirectFinger: true) == nil)
        let held = try f.files()
        precondition(held == original && f.writes.count == 0)
        f.resume()
        expect(await response.value, .ignored)
        expect(await lift(requesting), .ignored)
        expect(await lift(failed), .ignored)
        let saved = try f.files()
        precondition(!nav.busy && f.book.pages.pendingPageIDs.isEmpty && f.book.active == f.source)
        precondition(f.live.ink == .saved(draft) && f.book.pages.snapshot(for: f.source)?.revision == 1)
        precondition(f.writes.count == 0 && saved.count == 3 && saved["index"] == original["index"])
        precondition(saved[f.neighbor.uuidString] == original[f.neighbor.uuidString])
        precondition(saved[f.source.uuidString] != original[f.source.uuidString])
        print("PASS starts during save refused and late acknowledgment saves only the source")

        // Isolate the blocked-save guard from the busy navigation guard.
        let latest = f.live.ink
        f.live.ink = .blocked
        precondition(nav.begin(at: start, singleDirectFinger: true) == nil)
        f.live.ink = latest
        print("PASS idle navigation still refuses blocked ink")

        let mixed = begin(nav)
        precondition(nav.begin(at: start, singleDirectFinger: false) == nil)
        expect(await lift(mixed), .ignored)
        let pencil = begin(nav)
        f.live.pencilIdle = false
        nav.interrupt()
        precondition(nav.begin(at: start, singleDirectFinger: true) == nil)
        f.live.pencilIdle = true
        expect(await lift(pencil), .ignored)
        let pinch = begin(nav)
        let pan = f.live.viewport.begin()
        f.live.viewport.sample(pan, scale: 2, offset: CGPoint(x: 60, y: 0))
        f.live.viewport.end(pan, cancelled: false)
        nav.interrupt()
        let frame = f.live.viewport.frame
        precondition(nav.begin(at: start, singleDirectFinger: true) == nil)
        precondition(frame.offset.x == 60 && f.live.viewport.frame == frame)
        f.live.viewport.reset()
        expect(await lift(pinch), .ignored)
        let stale = begin(nav)
        let visit = f.live.session
        f.live.session = UUID()
        expect(await lift(stale), .refused(.stale))
        f.live.session = visit
        expect(await lift(stale), .ignored)
        let unchanged = try f.files()
        precondition(unchanged == saved && f.writes.count == 0)
        print("PASS mixed contact, reported Pencil and zoom interruptions, pan and stale visit cannot append")

        let fresh = begin(nav)
        expect(await lift(requesting), .ignored)
        let result = await lift(fresh)
        let added = f.book.active!
        expect(result, .selected(added))
        let ids = [f.neighbor, f.source, added]
        for _ in 0..<32 { expect(await lift(fresh), .ignored) }
        try checkPublication(f, ids)
        let after = try f.files()
        precondition(after.count == 4 && f.book.active == added)
        for id in ids.prefix(2) { precondition(after[id.uuidString] == saved[id.uuidString]) }
        print("PASS fresh fitted swipe reserves and publishes one blank, 32 duplicate releases ignored")
        return (ids, after)
    }

    static func checkPublication(_ f: Fixture, _ ids: [UUID]) throws {
        let added = ids[2]
        struct Index: Decodable {
            let order: [UUID]
            let active, pendingCreation: UUID?
        }
        let writes = try f.writes.trace!.map { try PropertyListDecoder().decode(Index.self, from: $0) }
        precondition(Set(ids).count == 3 && f.saves == 2 && writes.count == 2)
        precondition(writes[0].order == [f.neighbor, f.source] && writes[0].active == f.source)
        precondition(writes[0].pendingCreation == added)
        precondition(writes[1].order == ids && writes[1].active == added && writes[1].pendingCreation == nil)
    }

    static func previousVisit(_ root: URL) async throws {
        for replay in [true, false] {
            let directory = root.appendingPathComponent(replay ? "replay" : "matching")
            let (ids, files) = try await returnToSource(directory, replay: replay)
            try await checkReopen(directory, ids, files, source: Data([2, 3, 4]), revision: 2)
            print(replay ? "PASS prior visit receipt refused, fresh swipe creates one blank, reopen 1/2/0" :
                           "PASS current receipt authorizes the waiting swipe once, reopen 1/2/0")
        }
    }

    static func returnToSource(_ directory: URL, replay: Bool) async throws -> ([UUID], [String: Data]) {
        let f = try await Fixture(directory)
        let original = try f.files()
        let first = f.navigation()
        f.draft()
        f.saveMode = .hold
        let oldToken = begin(first)
        let canceled = Task { await first.release(oldToken, at: left, singleDirectFinger: true) }
        await f.waitForSave()
        first.detach()
        precondition(f.makeOwner() == nil)
        f.resume()
        expect(await canceled.value, .ignored)
        guard case .saved(let previous?) = f.live.ink else { preconditionFailure("missing first save") }
        let saved = try f.files()
        precondition(f.writes.count == 0 && saved.count == 3 && f.book.active == f.source)
        precondition(saved["index"] == original["index"] && saved[f.neighbor.uuidString] == original[f.neighbor.uuidString])
        precondition(f.book.pages.snapshot(for: f.source)?.revision == 1)

        // Revisit B via A. Persist the new edit in both cases. Only the returned receipt differs.
        let activation = f.book.paperSession
        try f.book.select(f.neighbor)
        precondition(f.book.active == f.neighbor)
        try f.book.select(f.source)
        precondition(f.book.paperSession != activation && f.book.active == f.source)
        f.live.session = UUID()
        let edit = f.book.pages.replace(Data([2, 3, 4]), on: f.source)!
        let current = Navigation.Edit(original: edit, session: f.live.session)
        precondition(previous.pageID == current.pageID && previous.session != current.session && previous.original != edit)
        f.live.ink = .needsCommit(current)
        let nav = f.makeOwner(replaying: replay ? previous : nil)!
        f.writes.trace = []
        let before = try f.files()
        let token = begin(nav)
        let waiting = Task { await nav.release(token, at: left, singleDirectFinger: true) }
        await f.waitForSave()
        precondition(nav.busy && nav.begin(at: start, singleDirectFinger: true) == nil)
        expect(await nav.release(token, at: left, singleDirectFinger: true), .ignored)
        let held = try f.files()
        precondition(held == before && f.writes.trace!.isEmpty && f.book.active == f.source)
        f.resume()
        var reply = await waiting.value
        f.saveMode = .refuse // An unexpected third save must fail instead of suspending the test.
        var completed = token
        precondition(f.saves == 2 && f.live.ink == .saved(current) && f.book.pages.pendingPageIDs.isEmpty)
        precondition(f.book.pages.snapshot(for: f.source)?.revision == 2)
        if replay {
            expect(reply, .refused(.save))
            let refused = try f.files()
            precondition(f.writes.trace!.isEmpty && f.book.active == f.source && refused.count == 3)
            precondition(refused["index"] == before["index"] && refused[f.source.uuidString] != before[f.source.uuidString])
            precondition(refused[f.neighbor.uuidString] == original[f.neighbor.uuidString])
            completed = begin(nav)
            expect(await nav.release(oldToken, at: left, singleDirectFinger: true), .ignored)
            expect(await nav.release(token, at: left, singleDirectFinger: true), .ignored)
            reply = await nav.release(completed, at: left, singleDirectFinger: true)
            let after = try f.files()
            precondition(after[f.source.uuidString] == refused[f.source.uuidString])
        }
        guard case .selected(let blank) = reply else { preconditionFailure("expected one blank") }
        expect(await nav.release(completed, at: left, singleDirectFinger: true), .ignored)
        let ids = [f.neighbor, f.source, blank]
        try checkPublication(f, ids)
        let after = try f.files()
        precondition(f.book.active == blank && after.count == 4 && after[f.neighbor.uuidString] == original[f.neighbor.uuidString])
        return (ids, after)
    }

    static func thumbnail(_ root: URL) async throws {
        let f = try await Fixture(root.appendingPathComponent("grid"))
        let nav = f.navigation()
        let ticket = nav.presentPages()!
        f.draft()
        f.saveMode = .refuse
        expect(await nav.choose(f.neighbor, revision: 1, in: ticket), .refused(.save))
        precondition(nav.grid != nil && nav.grid != ticket && f.book.active == f.source)
        f.saveMode = .success
        expect(await nav.choose(f.neighbor, revision: 1, in: ticket), .ignored)
        expect(await nav.choose(UUID(), revision: 1, in: nav.grid!), .refused(.unavailable))
        expect(await nav.choose(f.neighbor, revision: 0, in: nav.grid!), .refused(.stale))
        precondition(f.saves == 1, "stale tile started a save")
        f.failDecode = true
        expect(await nav.choose(f.neighbor, revision: 1, in: nav.grid!), .refused(.unavailable))
        precondition(nav.grid != nil && f.writes.count == 0 && f.book.active == f.source && f.saves == 1)
        f.failDecode = false
        let retry = nav.grid!
        nav.dismiss(ticket)
        expect(await nav.choose(f.neighbor, revision: 1, in: retry), .selected(f.neighbor))
        expect(await nav.choose(f.source, revision: 1, in: retry), .ignored)
        precondition(nav.grid == nil && f.book.active == f.neighbor && f.writes.count == 1 && f.saves == 2)
        print("PASS grid remains open on refusals, stale ID/revision/ticket rejected, fresh tap selects once")
    }

    static func coldThumbnail(_ root: URL) async throws {
        let directory = root.appendingPathComponent("cold")
        let a, b: UUID
        do {
            let f = try await Fixture(directory)
            a = f.neighbor
            b = f.source
        }
        let book = try InkNotebook(directory: directory)
        try await book.resume(blank: Data())
        _ = try await book.pages.open(b)
        precondition(book.pages.snapshot(for: a) == nil)
        let edit = book.pages.replace(Data([7]), on: b)!
        let size = CGSize(width: 800, height: 1000), session = UUID()
        var context = Swipe.Context(session: session, pages: [a, b],
                                    viewport: PaperViewport(pageID: b, paper: size, size: size)!,
                                    ink: .needsCommit(.init(original: edit, session: session)),
                                    pencilIdle: true, navigationIdle: true, horizontalPanRoom: 0)
        var saves = 0
        let nav = Navigation(current: { (book, context) }, save: { request in
            saves += 1
            guard try await book.pages.persist(request.original) else { return nil }
            context.ink = .saved(request)
            return request
        }, decode: { _ in })!
        let pages = directory.appendingPathComponent("folio-pages")
        let target = pages.appendingPathComponent(a.uuidString + ".folio-page")
        let parked = directory.appendingPathComponent("parked")
        let source = pages.appendingPathComponent(b.uuidString + ".folio-page")
        let index = directory.appendingPathComponent("folio-notebook.plist")
        let original = try [Data(contentsOf: source), Data(contentsOf: index)]
        let first = nav.presentPages()!
        // A missing synthetic record must be refused before the source save.
        try FileManager.default.moveItem(at: target, to: parked)
        expect(await nav.choose(a, revision: 1, in: first), .refused(.unavailable))
        try FileManager.default.moveItem(at: parked, to: target)
        let second = nav.grid!
        precondition(first != second && book.pages.snapshot(for: a) == nil && saves == 0)
        expect(await nav.choose(a, revision: 0, in: second), .refused(.stale))
        let after = try [Data(contentsOf: source), Data(contentsOf: index)]
        precondition(original == after && saves == 0 && book.active == b && book.pages.pendingPageIDs == [b])
        let retry = nav.grid!
        precondition(retry != second)
        expect(await nav.choose(a, revision: 1, in: second), .ignored)
        expect(await nav.choose(a, revision: 1, in: retry), .selected(a))
        precondition(saves == 1 && book.active == a && nav.grid == nil && book.pages.pendingPageIDs.isEmpty)
        print("PASS missing and stale cold destinations leave source pending, fresh retry saves and selects once")
    }

    static func interruption(_ root: URL) async throws {
        for variant in ["dismiss", "cancel", "wrong", "activation", "reversed"] {
            let f = try await Fixture(root.appendingPathComponent(variant))
            let nav = f.navigation()
            f.draft()
            f.saveMode = variant == "wrong" ? .wrongReceipt : .hold
            if variant == "dismiss" {
                let grid = nav.presentPages()!
                let task = Task { await nav.choose(f.neighbor, revision: 1, in: grid) }
                await f.waitForSave()
                nav.dismiss(grid)
                f.resume()
                expect(await task.value, .ignored)
                precondition(nav.grid == nil)
            } else {
                let token = begin(nav)
                let task = Task { await nav.release(token, at: left, singleDirectFinger: true) }
                if variant != "wrong" {
                    await f.waitForSave()
                    switch variant {
                    case "activation": f.book.renewPaperSession()
                    case "reversed":
                        f.live.pages.reverse()
                        precondition(nav.begin(at: start, singleDirectFinger: true) == nil)
                        f.live.pages.reverse()
                    default: nav.interrupt()
                    }
                    f.resume()
                }
                let reply = await task.value
                precondition(reply == .ignored || reply == .refused(.save), "unexpected transition in \(variant)")
            }
            precondition(f.book.active == f.source && f.writes.count == 0 && !nav.busy)
        }
        print("PASS Done during save, interruption, wrong receipt, new activation and restored order cannot navigate")
    }

    static func uncertainty(_ root: URL) async throws {
        for (name, viaGrid, write) in [("lost-select", true, 1), ("lost-reserve", false, 1), ("lost-append", false, 2)] {
            let f = try await Fixture(root.appendingPathComponent(name))
            let nav = f.navigation()
            f.writes.loseReplyAt = write
            let result = viaGrid ? await nav.choose(f.neighbor, revision: 1, in: nav.presentPages()!) :
                await nav.release(begin(nav), at: left, singleDirectFinger: true)
            expect(result, .reconcile)
            precondition(nav.begin(at: start, singleDirectFinger: true) == nil && f.writes.count == write)
            if let grid = nav.grid { expect(await nav.choose(f.neighbor, revision: 1, in: grid), .ignored) }
            nav.detach()
            precondition(f.writes.count == write && f.makeOwner() == nil, "lost reply reused the in-memory notebook")
        }
        print("PASS lost write acknowledgment blocks blind retry")
    }

    static func overlap(_ root: URL) async throws {
        let f = try await Fixture(root.appendingPathComponent("overlap"))
        let first = f.navigation()
        precondition(f.makeOwner() == nil, "two controllers could accept the same visit")
        f.draft()
        f.saveMode = .hold
        let token = begin(first)
        let task = Task { await first.release(token, at: left, singleDirectFinger: true) }
        await f.waitForSave()
        precondition(f.makeOwner() == nil, "overlap while awaiting save")
        f.resume()
        expect(await task.value, .selected(f.book.active!))
        precondition(f.writes.count == 2)
        let other = try await Fixture(root.appendingPathComponent("fresh-owner"))
        let prior = other.navigation()
        let old = begin(prior)
        prior.detach()
        let fresh = other.navigation()
        expect(await prior.release(old, at: left, singleDirectFinger: true), .ignored)
        expect(await fresh.release(begin(fresh), at: CGPoint(x: 480, y: 500), singleDirectFinger: true),
               .selected(other.neighbor))
        print("PASS duplicate owner refused before and during save, fresh owner can navigate after detach")
    }
}
