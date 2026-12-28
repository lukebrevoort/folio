import Foundation

@main @MainActor
private struct Check {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let library = try await PDFLibrary(root: root, blank: Data(), reader: testReader,
                                           decode: { _ in }, prepare: { $0 })
        try await library.addPDF(from: root.appendingPathComponent("Three.pdf"), admitted: { true })
        let book = library.openedPDF!, writer = book.writer, ids = book.pages.map(\.id)
        precondition(ids.count == 3)
        _ = try await writer.pages.open(ids[1])
        try writer.select(ids[1])
        let page = library.current.savedPage!, ticket = UUID().uuidString
        precondition(page.pageID == ids[1] && library.fixedPages)
        precondition(SelectedPDFGrant(displayed: page, fixedPages: false, ticket: ticket) == nil)
        precondition(SelectedPDFGrant(displayed: page, fixedPages: true, ticket: "bad") == nil)
        func make() -> SelectedPDFGrant {
            SelectedPDFGrant(displayed: page, fixedPages: true, ticket: ticket)!
        }
        func finish(_ grant: SelectedPDFGrant) -> PDFExport.Request? {
            grant.finish(current: .page(page), fixedPages: true, openedPDF: book,
                         currentTicket: ticket, admitted: true)
        }
        func spent(_ grant: SelectedPDFGrant) {
            precondition(grant.selection.isEmpty && !grant.toggle(ids[1]) && finish(grant) == nil)
        }
        let empty = make()
        precondition(finish(empty) == nil)
        spent(empty)
        let cancelled = make()
        cancelled.toggle(ids[1])
        cancelled.cancel()
        spent(cancelled)
        for change in ["book", "page", "visit", "revision", "order", "missing", "ticket", "absent",
                       "ordinary", "noPDF", "busy"] {
            let grant = make()
            grant.toggle(ids[2])
            grant.toggle(ids[0])
            let now = NotebookRoutes.Page(book: change == "book" ? UUID() : page.book,
                pageID: change == "page" ? ids[2] : page.pageID,
                session: change == "visit" ? UUID() : page.session,
                order: change == "order" ? [ids[1], ids[0], ids[2]] : ids,
                revision: change == "revision" ? page.revision + 1 : page.revision)
            let request = grant.finish(current: change == "missing" ? nil : .page(now),
                fixedPages: change != "ordinary", openedPDF: change == "noPDF" ? nil : book,
                currentTicket: change == "absent" ? nil : change == "ticket" ? UUID().uuidString : ticket,
                admitted: change != "busy")
            precondition(request == nil, change)
            spent(grant)
        }
        print("PASS empty, cancelled, 11 changed scopes or refusals and every replay")
        let grant = make()
        precondition(!grant.toggle(UUID()))
        for id in [ids[2], ids[1], ids[0], ids[1]] { precondition(grant.toggle(id)) }
        precondition(grant.selection == [ids[0], ids[2]])
        let request = finish(grant)!
        spent(grant)
        precondition(request.pageIDs == [ids[0], ids[2]] && request.page == ids[1])
        precondition(request.package == page.book && request.visit == page.session && request.revision == page.revision)
        let sent = try await PDFExport().send(request, from: book, reader: testReader, admitted: { true },
            render: { copy, url in
                precondition(copy.sheets.map(\.sourceIndex) == [0, 2] && copy.sourcePageCount == 3)
                precondition(copy.sheets.map(\.id) == [ids[0], ids[2]])
                // Supply only the staged output. This is a contract test, not a renderer check.
                try FileManager.default.copyItem(at: root.appendingPathComponent("Pair.pdf"), to: url)
            }, present: { _ in true })
        precondition(sent && library.current.savedPage == page)
        print("PASS active 2, toggle 3/2/1/2, capture 1+3, original grant consumed once")
        let held = make()
        held.toggle(ids[2])
        writer.renewPaperSession()
        precondition(finish(held) == nil)
        spent(held)
        print("PASS same-page reactivation refused even with old supplied scope")
        try await checkHost(library, root: root)
    }
}
