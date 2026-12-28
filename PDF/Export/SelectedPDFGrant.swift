import Foundation

/// One displayed fixed-document selection. Retain this instance alongside
/// the mounted canvas grant and cancel it on dismissal or replacement.
@MainActor
final class SelectedPDFGrant {
    private let displayed: NotebookRoutes.Page
    private let ticket: String
    private var selected = Set<UUID>()
    private var consumed = false

    init?(displayed: NotebookRoutes.Page, fixedPages: Bool, ticket: String) {
        guard fixedPages, displayed.valid, displayed.order.count <= PDFImports.maxPages,
              ticket.utf8.count == 36, UUID(uuidString: ticket) != nil else { return nil }
        self.displayed = displayed
        self.ticket = ticket
    }

    var selection: [UUID] { displayed.order.filter(selected.contains) }

    @discardableResult
    func toggle(_ id: UUID) -> Bool {
        guard !consumed, displayed.order.contains(id) else { return false }
        if !selected.insert(id).inserted { selected.remove(id) }
        return true
    }

    func cancel() {
        consumed = true
        selected.removeAll()
    }

    /// Called synchronously under the writer's input fence. The caller must
    /// also consume its canvas ticket and keep enforcing admission during send.
    /// The live values are comparisons only, never replacement credentials.
    func finish(current: NotebookRoutes.Location?, fixedPages: Bool, openedPDF: PDFNotebook?,
                currentTicket: String?, admitted: Bool) -> PDFExport.Request? {
        defer { cancel() }
        guard !consumed, !selected.isEmpty, admitted, !Task.isCancelled,
              fixedPages, current == .page(displayed), currentTicket == ticket,
              let book = openedPDF, book.package == displayed.book,
              book.pages.map(\.id) == displayed.order,
              OriginalPageTurns(originalID: book.package, writer: book.writer).savedPage == displayed
        else { return nil }
        let packet = [
            "op": "exportPDF", "ticket": ticket, "book": displayed.book.uuidString,
            "page": displayed.pageID.uuidString, "source": displayed.pageID.uuidString,
            "visit": displayed.session.uuidString, "revision": String(displayed.revision), "folder": "",
            "pageIDs": selection.map(\.uuidString).joined(separator: ",")
        ]
        return PDFExport.Request(packet: packet, ticket: ticket, owner: displayed)
    }
}
