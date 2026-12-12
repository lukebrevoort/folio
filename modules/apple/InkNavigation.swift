import Foundation

/// A saved snapshot is identified by the revision acknowledged by InkPages.
/// A pending draft never qualifies, even if the previous revision was saved.
struct SavedInk: PageSwipeEdit {
    let pageID: UUID
    let session: UUID
    let revision: UInt64
    let selectionGeneration: UUID
}

@MainActor
final class InkNavigation {
    typealias Writer = WriterViewport<SavedInk>
    struct Turn {
        fileprivate let id = UUID()
        // WriterViewport rotates its ticket on layout changes and interruptions.
        let layoutTicket: String
        let source: SavedInk
        let destination: UUID
    }

    let session = UUID()
    let writer: Writer
    let order: [UUID]
    private var finger: PageSwipe<SavedInk>.Token?
    private var issued: UUID?
    private var selecting = false
    var trackingFinger: Bool { finger != nil }
    private var started: SavedInk?

    init(viewport: PaperViewport, notebook: InkNotebook) {
        order = notebook.orderedPageIDs
        writer = Writer(context: .init(session: session, pages: order, viewport: viewport,
            ink: .blocked, pencilIdle: true, navigationIdle: true, horizontalPanRoom: 0))
    }

    private func saved(_ notebook: InkNotebook) -> SavedInk? {
        let id = writer.viewport.pageID
        guard notebook.active == id, order == notebook.orderedPageIDs,
              notebook.pages.pendingPageIDs.isEmpty,
              let page = notebook.pages.snapshot(for: id), !page.pending else { return nil }
        return SavedInk(pageID: id, session: session, revision: page.revision,
                        selectionGeneration: notebook.selectionGeneration)
    }

    func begin(_ point: CGPoint, in notebook: InkNotebook) {
        issued = nil
        guard let source = saved(notebook) else { return }
        writer.update(session: session, pencilIdle: true, navigationIdle: true,
                      ink: .saved(source), horizontalPanRoom: 0)
        finger = writer.beginSwipe(session: session, at: point, contact: .finger)
        started = source
    }

    func cancelFinger() {
        issued = nil
        if finger != nil { writer.interrupt() }
        finger = nil
        started = nil
    }

    func release(_ point: CGPoint, in notebook: InkNotebook) -> Turn? {
        guard let finger, let started, saved(notebook) == started,
              let destination = writer.releaseSwipe(finger, at: point, contact: .finger) else {
            cancelFinger()
            return nil
        }
        self.finger = nil
        self.started = nil
        let turn = Turn(layoutTicket: writer.ticket, source: started, destination: destination)
        issued = turn.id
        return turn
    }

    /// Called under the module's input lock and serial operation queue. Recheck after I/O.
    func select(_ turn: Turn, in notebook: InkNotebook, validate: (Data) throws -> Void,
                stillCurrent: () -> Bool) async throws -> Bool {
        guard !selecting, issued == turn.id else { return false }
        selecting = true
        defer {
            selecting = false
            if issued == turn.id { issued = nil }
        }
        func current() -> Bool {
            stillCurrent() && issued == turn.id && writer.ticket == turn.layoutTicket &&
                saved(notebook) == turn.source
        }
        guard current() else { return false }
        let target = try await notebook.pages.open(turn.destination)
        try validate(target.archive)
        guard current() else { return false }
        try notebook.select(turn.destination)
        return true
    }
}
