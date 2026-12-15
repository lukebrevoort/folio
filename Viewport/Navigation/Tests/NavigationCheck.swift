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
        func write(_ data: Data, to url: URL) throws {
            try data.write(to: url, options: .atomic)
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

    func makeOwner() -> Navigation? {
        Navigation(current: { (self.book, self.live) }, save: { edit in
            self.saves += 1
            if self.saveMode == .refuse { return nil }
            if self.saveMode == .hold {
                await withCheckedContinuation { self.waiting = $0 }
            }
            guard try await self.book.pages.persist(edit.original) else { return nil }
            self.live.ink = .saved(edit)
            if self.saveMode == .wrongReceipt { return Navigation.Edit(original: edit.original, session: UUID()) }
            return edit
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
        try await creation(root)
        try await heldContact(root)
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

    static func heldContact(_ root: URL) async throws {
        for variant in ["forged", "unknown", "newer", "misreported", "visit", "page", "order",
                        "double", "backward", "matched"] {
            let f = try await Fixture(root.appendingPathComponent("held-" + variant))
            let nav = f.navigation()
            f.draft()
            guard case .needsCommit(let captured) = f.live.ink else { preconditionFailure() }
            if variant == "forged" {
                f.live.ink = .needsCommit(.init(original: .init(pageID: f.source), session: f.live.session))
                precondition(nav.begin(at: start, singleDirectFinger: true) == nil)
                precondition(f.saves == 0 && f.writes.count == 0)
                continue
            }
            let token = begin(nav)
            var saved = captured
            // Both edits can be the first save of this page. A revision number
            // alone cannot distinguish the newer edit or a stale callback.
            if variant == "newer" || variant == "misreported" {
                let other = f.book.pages.replace(Data([2, 3, 4]), on: f.source)!
                saved = .init(original: other, session: f.live.session)
            }
            let committed = try await f.book.pages.persist(saved.original)
            precondition(committed && f.book.pages.savedRevision(for: saved.original) == 1)
            f.live.ink = .saved(saved)
            switch variant {
            case "unknown": f.live.ink = .saved(nil)
            case "misreported": f.live.ink = .saved(captured)
            case "visit": f.book.renewPaperSession()
            case "page": try f.book.select(f.neighbor)
            case "order": f.live.pages.reverse()
            case "double": precondition(nav.begin(at: start, singleDirectFinger: true) == nil)
            default: break
            }
            let before = try f.files()
            let end = variant == "backward" ? CGPoint(x: 480, y: 500) : left
            let result = await nav.release(token, at: end, singleDirectFinger: true)
            expect(await nav.release(token, at: left, singleDirectFinger: true), .ignored)
            let after = try f.files()
            precondition(f.saves == 0 && !nav.busy)
            if variant == "matched" {
                expect(result, .selected(f.book.active!))
                precondition(f.book.orderedIDs == [f.neighbor, f.source, f.book.active!] && f.writes.count == 2)
                precondition(before[f.source.uuidString] == after[f.source.uuidString])
                precondition(before[f.neighbor.uuidString] == after[f.neighbor.uuidString])
            } else {
                precondition(result == .refused(.stale) || result == .ignored, variant)
                precondition(after == before && f.book.orderedIDs == [f.neighbor, f.source])
            }
        }
        print("PASS only the captured save on a final forward contact appended, no second save or stale selection")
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
