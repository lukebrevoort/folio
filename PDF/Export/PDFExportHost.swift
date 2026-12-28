import Foundation

/// One per serialized writer. The module supplies the actual canvas object
/// and fresh route/input evidence under its existing input fence.
@MainActor
final class PDFExportHost {
    @MainActor struct Mount {
        let pdf: PDFNotebook
        let canvas: AnyObject
        let page: NotebookRoutes.Page

        init?(pdf: PDFNotebook?, canvas: AnyObject?, current: NotebookRoutes.Location?,
              fixedPages: Bool, admitted: Bool) {
            guard admitted, fixedPages, !Task.isCancelled, let pdf, let canvas,
                  case .page(let page)? = current, page.book == pdf.package,
                  page.order == pdf.pages.map(\.id), page.order.count <= PDFImports.maxPages,
                  OriginalPageTurns(originalID: pdf.package, writer: pdf.writer).savedPage == page
            else { return nil }
            self.pdf = pdf
            self.canvas = canvas
            self.page = page
        }
    }

    @MainActor private final class Owner {
        let ticket = UUID().uuidString
        let page: NotebookRoutes.Page
        let edits: [InkPages.Edit?]
        weak var writer: InkNotebook?
        weak var canvas: AnyObject?
        var selection: SelectedPDFGrant?

        init(_ mount: Mount) {
            page = mount.page
            writer = mount.pdf.writer
            canvas = mount.canvas
            edits = mount.page.order.map { mount.pdf.writer.pages.snapshot(for: $0)?.latest }
        }

        func matches(_ live: Mount?) -> Bool {
            guard let live, canvas === live.canvas, writer === live.pdf.writer, page == live.page,
                  OriginalPageTurns(originalID: live.pdf.package, writer: live.pdf.writer).savedPage == page
            else { return false }
            return edits == page.order.map { live.pdf.writer.pages.snapshot(for: $0)?.latest }
        }
    }

    let copies = PDFExport()
    private var issued: Owner?
    private var running: (owner: Owner, job: PDFExport.Request)?

    func ticket(for mount: Mount?) -> String? {
        guard running == nil else { return nil }
        if let issued, issued.matches(mount) { return issued.ticket }
        issued?.selection?.cancel()
        issued = mount.map(Owner.init)
        return issued?.ticket
    }

    private func live(_ ticket: String, _ mount: Mount?) -> Owner? {
        guard let owner = issued, owner.ticket == ticket else { return nil }
        guard owner.matches(mount) else { cancel(ticket); return nil }
        return owner
    }

    var selection: [UUID]? { issued?.selection?.selection }

    func update(_ fields: [String: String], on mount: Mount?) -> Bool {
        guard fields.count == 4, fields["op"] == "selectPDF", let ticket = fields["ticket"],
              let id = fields["id"], let owner = live(ticket, mount) else { return false }
        switch fields["action"] {
        case "begin": return id.isEmpty && begin(ticket, on: mount)
        case "cancel":
            guard id.isEmpty, owner.selection != nil else { return false }
            cancel(ticket)
            return true
        case "select", "deselect":
            guard let page = UUID(uuidString: id), let selection = owner.selection,
                  selection.selection.contains(page) == (fields["action"] == "deselect") else { return false }
            return selection.toggle(page)
        default: return false
        }
    }

    func invalidate() {
        if let issued { cancel(issued.ticket) }
        if let running { copies.cancel(running.job) }
    }

    func begin(_ ticket: String, on mount: Mount?) -> Bool {
        guard let owner = live(ticket, mount), owner.selection == nil else { return false }
        owner.selection = SelectedPDFGrant(displayed: owner.page, fixedPages: true, ticket: ticket)
        return owner.selection != nil
    }

    func toggle(_ id: UUID, ticket: String, on mount: Mount?) -> [UUID]? {
        guard let selection = live(ticket, mount)?.selection, selection.toggle(id) else { return nil }
        return selection.selection
    }

    func cancel(_ ticket: String) {
        guard issued?.ticket == ticket else { return }
        issued?.selection?.cancel()
        issued = nil
    }

    /// Consume a matching grant even if the selected list or scope is invalid.
    /// Packet IDs only confirm the retained selection. They never populate it.
    func take(_ packet: [String: Any], on mount: Mount?) -> PDFExport.Request? {
        guard let ticket = packet["ticket"] as? String, let owner = live(ticket, mount), let mount else { return nil }
        issued = nil
        defer { owner.selection?.cancel(); owner.selection = nil }
        guard let decoded = PDFExport.Request(packet: packet, ticket: ticket, owner: owner.page) else { return nil }
        let job: PDFExport.Request
        if let selection = owner.selection {
            guard decoded.pageIDs == selection.selection,
                  let selected = selection.finish(current: .page(mount.page), fixedPages: true,
                      openedPDF: mount.pdf, currentTicket: ticket, admitted: true) else { return nil }
            job = selected
        } else {
            guard decoded.pageIDs == nil else { return nil }
            job = decoded
        }
        running = (owner, job)
        return job
    }

    func admits(_ job: PDFExport.Request, on mount: Mount?) -> Bool {
        guard let running, running.job === job else { return false }
        return running.owner.matches(mount)
    }

    func complete(_ job: PDFExport.Request) {
        if running?.job === job { running = nil }
    }

    func retire(_ canvas: AnyObject) {
        if let issued, issued.canvas === canvas { cancel(issued.ticket) }
        if let running, running.owner.canvas === canvas { copies.cancel(running.job) }
    }
}
