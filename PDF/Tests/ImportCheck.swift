import Foundation

private func check(_ ok: Bool, line: UInt = #line) {
    precondition(ok, "PDF check failed at line \(line)")
}

@MainActor
private func swipe(_ routes: NotebookRoutes, _ location: NotebookRoutes.Location?,
                   paper: CGSize, expecting result: NotebookRoutes.Result) async {
    guard case let .page(page)? = location else { fatalError("No saved page") }
    let frame = PaperViewport(pageID: page.pageID, paper: paper, size: paper)!
    let contact = NotebookRoutes.Contact(displayed: page, viewport: frame, horizontalPanRoom: 0,
                                         singleDirectFinger: true, pencilIdle: true)
    let start = CGPoint(x: paper.width * 0.8, y: 100)
    let end = CGPoint(x: paper.width * 0.2, y: 100)
    let token = routes.begin(at: start, contact: contact)!
    check(await routes.release(token, at: end, contact: contact) == result)
    check(await routes.release(token, at: end, contact: contact) == .ignored)
}

@MainActor
private func ordinaryNotebook(_ directory: URL) async throws {
    let writer = try InkNotebook(directory: directory)
    try await writer.resume(blank: Data())
    let owner = try WriterNavigation(writer: writer, settled: { true }, decode: { _ in })
    guard case let .page(page)? = owner.committedLocation else { fatalError("No original") }
    check(await owner.routes.returnToLibrary(from: page) == .selected)
    guard case let .library(shelf)? = owner.committedLocation else { fatalError("No shelf") }
    check(await owner.routes.openNotebook(visit: shelf.visit.uuidString, folder: "",
                                          book: page.book.uuidString, page: page.pageID.uuidString) == .selected)
    check(writer.active == page.pageID)
    await swipe(owner.routes, owner.committedLocation, paper: CGSize(width: 800, height: 1000), expecting: .selected)
    let ids = try await writer.pages.list()
    check(ids.count == 2 && writer.active != page.pageID && writer.firstPageID == page.pageID)
    print("PASS blank notebook Continue and one append on duplicate release")
}

private enum Refusal: Error { case secondPage }

@MainActor
private func interrupted(_ root: URL, _ file: URL, cancel: Bool) async throws {
    let importer = PDFImports(root: root, reader: testReader, writeStagedIndex: { bytes, index in
        let pages = index.deletingLastPathComponent().appendingPathComponent("folio-pages")
        let files = try FileManager.default.contentsOfDirectory(atPath: pages.path)
        if files.filter({ $0.hasSuffix(".folio-page") }).count == 2 {
            if !cancel { throw Refusal.secondPage }
            withUnsafeCurrentTask { $0?.cancel() }
        }
        try bytes.write(to: index, options: .atomic)
    })
    do {
        _ = try await importer.publish(from: file)
        fatalError("Published interrupted import")
    } catch Refusal.secondPage where !cancel {
        print("PASS refused page-two index commit")
    } catch is CancellationError where cancel {
        print("PASS cancelled with both pages staged")
    }
}

// Disposable, opaque byte tokens for the existing storage tests. Never a PencilKit encoding.
private let points = [CGPoint(x: 49, y: 351), CGPoint(x: 281, y: 384)]
private func mark(_ sheet: PDFNotebook.Page, edited: Bool = false) -> Data {
    let point = sheet.geometry.paperPoint(points[sheet.sourceIndex])
    return Data([edited ? 2 : 1, UInt8(sheet.sourceIndex), UInt8(Int(point.x) >> 8),
                 UInt8(Int(point.x) & 255), UInt8(Int(point.y) >> 8), UInt8(Int(point.y) & 255)])
}

@MainActor
private func save(_ notebook: PDFNotebook, _ sheet: PDFNotebook.Page, edited: Bool = false) async throws {
    let writer = notebook.writer
    check(writer.active == sheet.id)
    let edit = writer.pages.replace(mark(sheet, edited: edited), on: sheet.id)!
    check(try await writer.pages.persist(edit))
}

@main @MainActor
private struct ImportCheck {
    static func main() async throws {
        let mode = CommandLine.arguments[1]
        let base = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let root = base.appendingPathComponent("imports")
        let file = base.appendingPathComponent("lecture.pdf")
        let reference = base.appendingPathComponent("receipt.json")
        let store = PDFImports(root: root, reader: testReader)
        switch mode {
        case "seed":
            try checkGeometry()
            try await ordinaryNotebook(base.appendingPathComponent("ordinary"))
            return
        case "publish":
            let receipt = try await store.publish(from: file)
            try JSONEncoder().encode(receipt).write(to: reference, options: .withoutOverwriting)
            return
        case "refuse", "cancel":
            try await interrupted(root, file, cancel: mode == "cancel")
            return
        case "limit":
            do {
                _ = try await store.publish(from: base.appendingPathComponent("large.pdf"))
                fatalError("Published over budget")
            } catch PDFImportError.limit { return }
        case "local":
            for url in [URL(string: "https://example.invalid/lecture.pdf")!, root, base.appendingPathComponent("link.pdf")] {
                do { _ = try await store.publish(from: url); fatalError("Accepted non-local or non-regular file") }
                catch PDFImportError.unavailable {}
            }
            return
        default: break
        }
        let receipt = try JSONDecoder().decode(PDFReceipt.self, from: Data(contentsOf: reference))
        if mode == "reject" {
            do { _ = try await store.reopen(receipt); fatalError("Reopened mismatched package") }
            catch PDFImportError.mismatch { return }
            catch PDFImportError.unavailable { return }
        }
        let book = try await store.reopen(receipt)
        let writer = book.writer
        let first = book.pages[0], second = book.pages[1]
        check(book.package == receipt.package && book.pages.count == 2 && first.id != second.id)
        check(book.background(for: first.id) == first && book.background(for: second.id) == second)
        check(book.background(for: UUID()) == nil)
        let a = try await writer.pages.open(first.id)
        let b = try await writer.pages.open(second.id)
        let fixed = PDFPageTurns(book, settled: { true }, decode: { _ in })
        if mode == "mark" {
            check(writer.active == first.id && a.archive.isEmpty && b.archive.isEmpty && a.revision == 0 && b.revision == 0)
            try await save(book, first)
            await swipe(fixed.routes, fixed.committedLocation, paper: first.geometry.paperSize, expecting: .selected)
            try await save(book, second)
            return
        }
        check(writer.active == second.id && a.archive == mark(first) && a.revision == 1)
        check(b.archive == mark(second, edited: mode == "verify") && b.revision == (mode == "verify" ? 2 : 1))
        switch mode {
        case "fixed":
            await swipe(fixed.routes, fixed.committedLocation, paper: second.geometry.paperSize, expecting: .refused)
            check(writer.active == second.id && !fixed.routes.needsRecovery)
            check(try await Set(writer.pages.list()) == [first.id, second.id])
            do { _ = try await store.reopen(receipt); fatalError("Opened a second writer") }
            catch PageStoreError.alreadyOpen {}
        case "edit": try await save(book, second, edited: true)
        case "verify": break
        default: fatalError("Unexpected operation")
        }
    }
}
