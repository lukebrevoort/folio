#if FOLIO_EDIT_REPLAY
import Foundation

/// Exclusive notebook owner in the offline native preview. No public writer or ticket lookup.
@MainActor
final class EditingSession<Archive: StrokeArchive> {
    typealias Editor = InkEditor<Archive>
    struct Ticket: Equatable {
        let page: UUID
        let revision: UInt64
        fileprivate let generation = UUID()
    }

    struct Frame {
        let ticket: Ticket
        let page: InkPages.Snapshot
        let selected: [Int]
        let drawing: Bool
    }

    enum Command {
        case beginStroke, finishStroke(Data), abandonStroke, retry
        case tool(Editor.Action), open(UUID), remount
    }

    enum Result {
        case dropped
        case refused(Frame)
        case accepted(Frame)
    }

    private let notebook: InkNotebook
    private var current: Ticket?
    private var drawing = false
    private var retryBase: InkPages.Snapshot?
    private var selected: [Int] = []
    private var clipboard: [Archive.Stroke] = []

    private init(directory: URL) throws {
        notebook = try InkNotebook(directory: directory)
    }

    static func resume(directory: URL, blank: Data) async throws -> (EditingSession, Frame) {
        _ = try Editor.validated(blank)
        let owner = try EditingSession(directory: directory)
        try await owner.notebook.resume(blank: blank)
        guard let id = owner.notebook.active, owner.notebook.contains(id) else { throw InkEditError.stale }
        try await owner.validatePage(id)
        return (owner, owner.issue(id))
    }

    private func validatePage(_ id: UUID) async throws {
        guard notebook.contains(id) else { throw InkEditError.stale }
        try await notebook.pages.openValidated(id) { _ = try Editor.validated($0) }
    }

    private func issue(_ id: UUID) -> Frame {
        // Only a successfully opened page can become active.
        let page = notebook.pages.snapshot(for: id)!
        let ticket = Ticket(page: id, revision: page.revision)
        current = ticket
        return Frame(ticket: ticket, page: page, selected: selected, drawing: drawing)
    }

    func send(_ command: Command, using ticket: Ticket) async -> Result {
        let pages = notebook.pages
        let id = ticket.page
        guard current == ticket, notebook.active == id,
              let snapshot = pages.snapshot(for: id), snapshot.revision == ticket.revision else {
            return .dropped
        }
        if drawing {
            switch command {
            case .finishStroke, .abandonStroke: break
            default:
                // A refused transition must not invalidate the in-flight Pencil completion.
                return .refused(Frame(ticket: ticket, page: snapshot, selected: selected, drawing: true))
            }
        }
        current = nil // Consume before any await, including same-revision commands.
        do {
            switch command {
            case .finishStroke(let bytes):
                guard drawing else { throw InkEditError.refused }
                _ = try Editor.validated(bytes)
                drawing = false
                // Capture the finished stroke before the first fallible disk read.
                // Both initial persistence and retry require the original disk base.
                if let edit = pages.replace(bytes, on: id) {
                    retryBase = snapshot
                    try await pages.verify(id, against: snapshot)
                    guard try await pages.persist(edit) else { throw InkEditError.stale }
                    retryBase = nil
                }
            case .abandonStroke:
                guard drawing else { throw InkEditError.refused }
                drawing = false
            case .retry:
                guard snapshot.pending, let base = retryBase else { throw InkEditError.refused }
                try await pages.verify(id, against: base)
                guard try await pages.retry(id) else { throw InkEditError.refused }
                retryBase = nil
            case .tool(.pan), .tool(.cancel):
                selected = []
            default:
                try notebook.ensureSaved()
                try await pages.verify(id, against: snapshot)
                switch command {
                case .beginStroke:
                    selected = []
                    drawing = true
                case .open(let target):
                    try await validatePage(target)
                    try notebook.select(target)
                    selected = []
                    return .accepted(issue(target))
                case .remount:
                    selected = []
                    clipboard = []
                case .tool(let action):
                    try await apply(action, on: id, archive: snapshot.archive)
                default: throw InkEditError.refused
                }
            }
            return .accepted(issue(id))
        } catch {
            // Failed drawing saves remain pending for retry. Failed tool writes roll back.
            return .refused(issue(id))
        }
    }

    private func apply(_ action: Editor.Action, on id: UUID, archive: Data) async throws {
        let pages = notebook.pages
        let indices = selected
        selected = []
        switch action {
        case .undo: try await pages.commitTool(on: id) { pages.undo(on: id) }
        case .redo: try await pages.commitTool(on: id) { pages.redo(on: id) }
        default:
            var proposed = clipboard
            var selection: [Int] = []
            if let bytes = try Editor.plan(action, original: archive, indices: indices,
                                           selected: &selection, clipboard: &proposed) {
                try await pages.commitTool(on: id) { pages.replace(bytes, on: id) }
            }
            clipboard = proposed
            selected = selection
        }
    }
}

#if canImport(PencilKit)
typealias PencilEditingSession = EditingSession<PencilArchive>
#endif
#endif
