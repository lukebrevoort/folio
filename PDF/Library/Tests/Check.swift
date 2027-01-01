import Foundation

private func check(_ ok: Bool, line: UInt = #line) {
    precondition(ok, "PDF Library check failed at line \(line)")
}

@MainActor
private func page(_ nav: WriterNavigation) -> NotebookRoutes.Page {
    guard case let .page(page)? = nav.committedLocation else { fatalError("Missing saved page") }
    return page
}

@MainActor
private func leave(_ nav: WriterNavigation) async -> SavedShelf {
    check(await nav.routes.returnToLibrary(from: page(nav)) == .selected)
    guard case let .library(shelf)? = nav.committedLocation else { fatalError("No Library") }
    return shelf
}

private func command(_ shelf: SavedShelf, _ item: SavedShelf.Item, _ id: UUID) -> WriterCommand {
    WriterCommand(["op": "openNotebook", "book": item.id.uuidString, "page": id.uuidString,
                   "visit": shelf.visit.uuidString, "folder": "", "source": "", "revision": ""])!
}

@MainActor
private func swipe(_ nav: WriterNavigation, _ result: NotebookRoutes.Result) async {
    let from = page(nav)
    let size = CGSize(width: 720, height: 880)
    let viewport = PaperViewport(pageID: from.pageID, paper: size, size: size)!
    let contact = NotebookRoutes.Contact(displayed: from, viewport: viewport, horizontalPanRoom: 0,
                                         singleDirectFinger: true, pencilIdle: true)
    let token = nav.routes.begin(at: CGPoint(x: 500, y: 180), contact: contact)!
    let end = CGPoint(x: 110, y: 180)
    check(await nav.routes.release(token, at: end, contact: contact) == result)
    check(await nav.routes.release(token, at: end, contact: contact) == .ignored)
}

@MainActor
private func mark(_ nav: WriterNavigation, _ bytes: [UInt8]) async throws {
    let from = page(nav)
    let edit = nav.writer.pages.replace(Data(bytes), on: from.pageID)!
    check(nav.committedLocation == nil)
    check(await nav.routes.returnToLibrary(from: from) == .ignored)
    check(try await nav.writer.pages.persist(edit))
}

@MainActor
private final class Admission {
    var settled = true
    var refuseRenderer = false
    var loseVisit = false
    var replaceOrigin = false
    var attached = true
    var refuseDecode = false
    func decode(_ data: Data) throws {
        if refuseDecode { throw PDFImportError.mismatch }
    }
}

@main @MainActor
private struct Check {
    static func main() async throws {
        let mode = CommandLine.arguments[1]
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let file = root.appendingPathComponent("Lecture.pdf")
        let gate = Admission()
        let catalog = try await PDFLibrary(root: root, blank: Data(), reader: testReader,
                                           decode: { try gate.decode($0) }, prepare: { book in
            if gate.refuseRenderer { throw PDFImportError.unavailable }
            if gate.loseVisit { gate.settled = false }
            if gate.replaceOrigin { gate.attached = false }
            return PDFUnderlay(book)
        })
        let nav = try WriterNavigation(writer: catalog.ordinary.writer, catalog: catalog,
                                       settled: { gate.settled }, decode: { try gate.decode($0) })
        let original = catalog.ordinary.originalID
        switch mode {
        case "blank":
            let shelf = await leave(nav)
            let source = catalog.current.savedPage!
            let request = FilingVisit.Request.createNotebook(shelf.visit, "Travel")
            var calls = 0
            do {
                try await catalog.createBlank(title: "Cancelled") { calls += 1; return calls == 1 }
                fatalError("lost admission")
            } catch PDFImportError.unavailable {}
            check(calls == 2 && catalog.shelf(visit: shelf.visit) == shelf)
            gate.refuseDecode = true
            check(await nav.applyFiling(request, admitted: { true }) == nil)
            gate.refuseDecode = false
            check(await nav.applyFiling(request, admitted: { true }) != nil)
            check(await nav.applyFiling(request, admitted: { true }) == nil)
            let opened = page(nav)
            let created = await leave(nav)
            let item = created.items.last!
            check(created.items.count == 2 && created.recent == item.id && item.parentID == nil)
            check(source == catalog.ordinary.savedPage && item.title == "Travel" && item.pageIDs.count == 1)
            check(opened.book == item.id && opened.order == item.pageIDs && opened.pageID == item.pageIDs[0])
            check(await nav.navigate(command(created, item, item.pageIDs[0])) == .selected)
            check(nav.book == item.id && nav.writer !== catalog.ordinary.writer)
            check(!catalog.fixedPages && catalog.openedPDF == nil && catalog.background == nil)
            try await mark(nav, [11])
            await swipe(nav, .selected)
            try await mark(nav, [22])
            check(page(nav).order.count == 2)
            print("PASS blank late cancellation, decode refusal, root creation, direct open and updated Continue, append and ink")
        case "blankCold":
            let live = page(nav)
            check(live.book != original && live.order.count == 2 && live.pageID == live.order[1])
            check(nav.writer.pages.snapshot(for: live.pageID)?.archive == Data([22]))
            check(await nav.routes.openPage(live.order[0], from: live) == .selected)
            check(nav.writer.pages.snapshot(for: live.order[0])?.archive == Data([11]))
            let shelf = await leave(nav)
            check(await nav.applyFiling(.createNotebook(shelf.visit, "Weather"), admitted: { true }) != nil)
            let weather = page(nav)
            let next = await leave(nav)
            check(weather.book == next.items[2].id && next.recent == weather.book && next.items[1].pageIDs == live.order)
            check(next.recoveryBook == original)
            let removeRecovery = FilingVisit.Request.trash(.init(visit: next.visit, id: original,
                title: next.items[0].title, action: .trashNotebook))
            check(await nav.applyFiling(removeRecovery, admitted: { true }) == nil)
            check(nav.committedLocation == .library(next))
            let second = next.items[2]
            check(await nav.navigate(command(next, second, second.pageIDs[0])) == .selected)
            try await mark(nav, [33])
            let saved = await leave(nav)
            check(await nav.importPDF(visit: saved.visit) { file } == .selected)
            check(catalog.fixedPages && catalog.openedPDF != nil)
            print("PASS cold append, select Page 1, park writable books and switch to PDF")
        case "blankBack":
            check(catalog.fixedPages)
            let shelf = await leave(nav)
            let travel = shelf.items.first { $0.title == "Travel" }!
            check(shelf.positions.first { $0.notebookID == travel.id }?.pageID == travel.pageIDs[0])
            check(await nav.navigate(command(shelf, travel, travel.pageIDs[0])) == .selected)
            check(!catalog.fixedPages && catalog.openedPDF == nil)
            check(nav.writer.pages.snapshot(for: travel.pageIDs[0])?.archive == Data([11]))
            print("PASS cold PDF back to parked writable book at saved page")
        case "blankMissing":
            check(catalog.needsLibrary && nav.inLibrary)
            guard case let .library(shelf)? = nav.committedLocation else { fatalError() }
            check(shelf.recent == nil && shelf.items.count == 4 && shelf.recoveryBook == original)
            check(await nav.navigate(command(shelf, shelf.items[0], shelf.positions[0].pageID)) == .selected)
            print("PASS missing writable root left unavailable, explicit recovery to ordinary")
        case "blankRecovered":
            let shelf = await leave(nav)
            let travel = shelf.items.first { $0.title == "Travel" }!
            check(await nav.navigate(command(shelf, travel, travel.pageIDs[0])) == .selected)
            check(nav.writer.pages.snapshot(for: travel.pageIDs[0])?.archive == Data([11]))
            print("PASS recovered position after root restored without reseeding")
        case "ordinary":
            check(nav.book == original && !catalog.fixedPages)
            let shelf = await leave(nav)
            check(await nav.navigate(command(shelf, shelf.items[0], shelf.positions[0].pageID)) == .selected)
            await swipe(nav, .selected)
            try await mark(nav, [9])
            print("PASS ordinary Continue, one blank, accepted mark and pending gate")
        case "failures":
            let shelf = await leave(nav)
            let before = nav.committedLocation
            check(await nav.importPDF(visit: UUID()) { fatalError("stale picker") } == .refused)
            check(await nav.importPDF(visit: shelf.visit) {
                check(await nav.importPDF(visit: shelf.visit) { fatalError("second picker") } == .refused)
                check(await nav.navigate(command(shelf, shelf.items[0], shelf.positions[0].pageID)) == .ignored)
                return nil
            } == .cancelled)
            check(nav.committedLocation == before)
            check(await nav.importPDF(visit: shelf.visit) { throw PDFImportError.unavailable } == .refused)
            gate.refuseRenderer = true
            check(await nav.importPDF(visit: shelf.visit) { file } == .refused)
            gate.refuseRenderer = false
            gate.replaceOrigin = true
            check(await nav.importPDF(visit: shelf.visit, retainsOrigin: { gate.attached }) { file } == .refused)
            check(!gate.attached && nav.committedLocation == before)
            gate.replaceOrigin = false
            gate.loseVisit = true
            check(await nav.importPDF(visit: shelf.visit) { file } == .refused)
            gate.settled = true
            check(nav.committedLocation == before && catalog.shelf(visit: shelf.visit) == shelf)
            print("PASS cancel, stale visit, overlapping request, picker failure, render refusal, replaced session and late loss of admission")
        case "import":
            let shelf = await leave(nav)
            check(shelf.items.count == 1 && shelf.items[0].pageIDs.count == 2)
            check(await nav.importPDF(visit: shelf.visit) { file } == .selected)
            check(nav.book != original && catalog.fixedPages && catalog.background != nil)
            check(await nav.importPDF(visit: shelf.visit) { fatalError("duplicate import") } == .refused)
            let a = page(nav)
            check(a.order.count == 2 && a.pageID == a.order[0])
            try await mark(nav, [1, 39, 49])
            await swipe(nav, .selected)
            let b = page(nav)
            check(b.pageID == a.order[1])
            try await mark(nav, [2, 1, 108, 1, 15])
            await swipe(nav, .refused)
            check(page(nav).pageID == b.pageID && page(nav).order == a.order)
            let append = WriterCommand(["op": "newPage", "book": b.book.uuidString, "page": b.pageID.uuidString,
                                        "visit": b.session.uuidString, "source": b.pageID.uuidString,
                                        "revision": String(page(nav).revision), "folder": ""])!
            check(!nav.accepts(append))
            print("PASS import, marks on both pages, fitted turn, final swipe and manual append refused")
        case "second":
            let first = page(nav)
            check(first.pageID == first.order[1])
            let old = await leave(nav)
            check(old.items.count == 2 && old.recent == first.book)
            check(await nav.importPDF(visit: old.visit) { file } == .selected)
            let second = page(nav)
            check(first.book != second.book && Set(first.order).isDisjoint(with: second.order))
            let shelf = await leave(nav)
            check(shelf.items.map(\.title) == ["My notebook", "Lecture", "Lecture (2)"])
            let resume = command(shelf, shelf.items[1], first.pageID)
            check(!nav.accepts(command(old, old.items[1], first.pageID)))
            check(!nav.accepts(command(shelf, shelf.items[2], first.pageID)))
            check(!nav.accepts(command(shelf, shelf.items[1], first.order[0])))
            gate.refuseDecode = true
            check(await nav.navigate(resume) == .refused)
            gate.refuseDecode = false
            check(nav.committedLocation == .library(shelf))
            check(await nav.navigate(resume) == .selected && nav.book == first.book)
            check(page(nav).pageID == first.pageID)
            print("PASS duplicate names, wrong visit, wrong owner, stale position, decode refusal and fresh retry")
        case "cold":
            let before = page(nav)
            check(before.pageID == before.order[1] && catalog.fixedPages)
            let shelf = await leave(nav)
            check(shelf.recent == before.book && shelf.positions[1].pageID == before.pageID)
            let resume = command(shelf, shelf.items[1], before.pageID)
            check(await nav.navigate(resume) == .selected)
            check(page(nav).session != before.session && page(nav).pageID == before.pageID)
            check(nav.writer.pages.snapshot(for: before.pageID)?.archive == Data([2, 1, 108, 1, 15]))
            try await mark(nav, [3, 1, 108, 1, 15])
            print("PASS cold Continue without original, same page and editable separate record")
        case "back":
            let previous = page(nav)
            check(nav.writer.pages.snapshot(for: previous.pageID)?.archive == Data([3, 1, 108, 1, 15]))
            let shelf = await leave(nav)
            check(await nav.navigate(command(shelf, shelf.items[0], shelf.positions[0].pageID)) == .selected)
            check(!catalog.fixedPages && nav.book == original && page(nav).order.count == 2)
            check(nav.writer.pages.snapshot(for: page(nav).pageID)?.archive == Data([9]))
            await swipe(nav, .selected)
            check(page(nav).order.count == 3)
            print("PASS cold edited page, back to ordinary saved notebook and one new blank")
        case "missing":
            check(!catalog.fixedPages && page(nav).order.count == 3)
            let shelf = await leave(nav)
            check(shelf.recent == original)
            check(await nav.navigate(command(shelf, shelf.items[1], shelf.positions[1].pageID)) == .refused)
            check(nav.committedLocation == .library(shelf))
            print("PASS unavailable owned source cannot switch notebooks or change Continue")
        default: fatalError("Unknown test")
        }
    }
}
