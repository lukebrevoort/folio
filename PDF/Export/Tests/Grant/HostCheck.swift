import Foundation

@MainActor
func checkHost(_ library: PDFLibrary<PDFNotebook>, root: URL) async throws {
    let host = PDFExportHost(), first = NSObject(), second = NSObject()
    let book = library.openedPDF!, ids = book.pages.map(\.id)
    func mount(_ canvas: NSObject, admitted: Bool = true) -> PDFExportHost.Mount? {
        PDFExportHost.Mount(pdf: library.openedPDF, canvas: canvas, current: library.current.savedPage.map {
            .page($0)
        }, fixedPages: library.fixedPages, admitted: admitted)
    }
    func packet(_ ticket: String, _ selection: [UUID]? = nil) -> [String: Any] {
        let page = library.current.savedPage!
        var fields = ["ticket": ticket, "op": "exportPDF", "book": page.book.uuidString,
                      "page": page.pageID.uuidString, "source": page.pageID.uuidString, "folder": "",
                      "visit": page.session.uuidString, "revision": String(page.revision)]
        if let selection { fields["pageIDs"] = selection.map(\.uuidString).joined(separator: ",") }
        return fields
    }
    let old = host.ticket(for: mount(first))!
    precondition(host.ticket(for: mount(first)) == old)
    precondition(host.begin(old, on: mount(first)))
    precondition(host.toggle(ids[0], ticket: old, on: mount(first)) == [ids[0]])
    let fresh = host.ticket(for: mount(second))!
    precondition(old != fresh)
    host.retire(first)
    host.cancel(old)
    precondition(host.take(packet(old, [ids[0]]), on: mount(second)) == nil)
    precondition(host.take(packet(fresh, [ids[0]]), on: mount(second)) == nil)
    precondition(host.take(packet(fresh), on: mount(second)) == nil)
    let whole = host.ticket(for: mount(second))!
    let all = host.take(packet(whole), on: mount(second))!
    precondition(all.pageIDs == nil && host.ticket(for: mount(second)) == nil)
    precondition(host.take(packet(whole), on: mount(second)) == nil)
    host.complete(all)
    precondition(host.take(packet(whole), on: mount(second)) == nil)
    print("PASS canvas replacement, old callback isolation, no rebound IDs, whole-book omission, replay")

    for fault in ["cancel", "empty", "omit", "changed", "order", "blocked", "retire", "visit"] {
        let ticket = host.ticket(for: mount(second))!
        precondition(host.begin(ticket, on: mount(second)))
        if fault != "empty" {
            precondition(host.toggle(ids[2], ticket: ticket, on: mount(second)) == [ids[2]])
            precondition(host.toggle(ids[0], ticket: ticket, on: mount(second)) == [ids[0], ids[2]])
        }
        let good = packet(ticket, [ids[0],ids[2]])
        if fault == "cancel" { host.cancel(ticket) }
        if fault == "retire" { host.retire(second) }
        if fault == "visit" { book.writer.renewPaperSession() }
        let attempt = fault == "omit" ? packet(ticket) : fault == "changed" ? packet(ticket,[ids[0]]) :
                      fault == "order" ? packet(ticket,[ids[2],ids[0]]) : good
        precondition(host.take(attempt, on: mount(second, admitted: fault != "blocked")) == nil, fault)
        precondition(host.take(good, on: mount(second)) == nil)
        precondition(!host.begin(ticket, on: mount(second)))
    }
    print("PASS cancelled, empty, omitted, substituted, reordered, blocked, retired and stale selection")

    func save(_ value: UInt8) async throws {
        _ = try await book.writer.pages.open(ids[0])
        let edit = book.writer.pages.replace(Data([value]), on: ids[0])!
        let ok = try await book.writer.pages.persist(edit)
        precondition(ok)
    }
    func job() -> PDFExport.Request {
        let ticket = host.ticket(for: mount(second))!
        precondition(host.begin(ticket, on: mount(second)))
        for id in [ids[2],ids[0]] { precondition(host.toggle(id, ticket: ticket, on: mount(second)) != nil) }
        return host.take(packet(ticket, [ids[0],ids[2]]), on: mount(second))!
    }
    let stale = job()
    try await save(17)
    precondition(!host.admits(stale, on: mount(second)))
    do {
        _ = try await host.copies.send(stale, from: book, reader: testReader,
            admitted: { host.admits(stale, on: mount(second)) },
            render: { _, _ in fatalError("Ran invalidated job") },
            present: { _ in fatalError("Presented invalidated job") })
        fatalError("Changed selection accepted")
    } catch PDFImportError.unavailable {}
    host.complete(stale)
    let active = job()
    host.complete(stale)
    let sent = try await host.copies.send(active, from: book, reader: testReader,
        admitted: { host.admits(active, on: mount(second)) },
        render: { copy, url in
            try await save(42)
            precondition(copy.sheets.map(\.sourceIndex) == [0,2])
            precondition(copy.sheets.map(\.revision) == [1,0])
            precondition(copy.sheets[0].ink == Data([17]))
            precondition(book.writer.pages.snapshot(for: ids[0])?.archive == Data([42]))
            try FileManager.default.copyItem(at: root.appendingPathComponent("Pair.pdf"), to: url)
        }, present: { _ in true })
    precondition(sent)
    host.complete(active)
    let retired = job()
    do {
        _ = try await host.copies.send(retired, from: book, reader: testReader,
            admitted: { host.admits(retired, on: mount(second)) },
            render: { _, _ in host.retire(second) },
            present: { _ in fatalError("Retired job presented") })
        fatalError("Retirement ignored")
    } catch is CancellationError {}
    host.complete(retired)
    print("PASS pre-capture edit denied, stale completion isolated, snapshot frozen, render retirement cancelled")
}
