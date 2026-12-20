import Foundation

/// Turns on the original Folio notebook, using only the existing open writer.
/// Do not construct an InkNotebook from a catalog notebook directory.
@MainActor
struct OriginalPageTurns {
    let originalID: UUID
    let writer: InkNotebook

    /// The module must also exclude an unsettled stroke or queued operation.
    var savedPage: NotebookRoutes.Page? {
        guard let id = writer.active, let page = writer.pages.snapshot(for: id),
              !page.pending, writer.pages.pendingPageIDs.isEmpty,
              let rows = writer.state(saving: false)["pages"] as? [[String: String]] else { return nil }
        let order = rows.compactMap { $0["id"].flatMap(UUID.init(uuidString:)) }
        guard order.count == rows.count, Set(order).count == order.count, order.contains(id) else { return nil }
        return .init(book: originalID, pageID: id, session: writer.paperSession, order: order, revision: page.revision)
    }

    /// Called inline under the module's input fence. No new writer or save queue.
    func apply(_ request: NotebookRoutes.Request, admitted: @MainActor () -> Bool,
               decode: @MainActor (Data) throws -> Void) async throws -> NotebookRoutes.Acknowledgment {
        switch request {
        case let .openPage(from, id):
            guard savedPage == from, from.order.contains(id), from.pageID != id, admitted() else { return .refused }
            do {
                let target = try await writer.pages.open(id)
                guard !target.pending else { return .refused }
                try decode(target.archive)
                guard writer.pages.snapshot(for: id)?.revision == target.revision else { return .refused }
            } catch { return .refused }
            guard savedPage == from, admitted() else { return .refused }
            try writer.select(id)
            return .selected
        case let .append(from):
            guard savedPage == from, from.order.last == from.pageID, admitted() else { return .refused }
            // The production drawing decoder accepts empty Data as blank.
            try await writer.create(blank: Data())
            guard let id = writer.active, let page = writer.pages.snapshot(for: id),
                  page.archive.isEmpty, page.revision == 0, !page.pending else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return .blank(id)
        case .openNotebook, .returnToLibrary: return .refused
        }
    }
}
