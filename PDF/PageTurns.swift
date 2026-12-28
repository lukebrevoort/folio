import Foundation

/// Use for a fixed PDF instead of the appendable blank-notebook route.
/// The host still owns contact admission, save settlement and drawing decode.
@MainActor
final class PDFPageTurns: NotebookRouteOwner {
    private let source: PDFNotebook
    private let turns: OriginalPageTurns
    private let settled: @MainActor () -> Bool
    private let decode: @MainActor (Data) throws -> Void
    private(set) lazy var routes = NotebookRoutes(owner: self)

    init(_ source: PDFNotebook, settled: @escaping @MainActor () -> Bool,
         decode: @escaping @MainActor (Data) throws -> Void) {
        self.source = source
        turns = OriginalPageTurns(originalID: source.package, writer: source.writer)
        self.settled = settled
        self.decode = decode
    }

    var committedLocation: NotebookRoutes.Location? {
        guard settled(), let page = turns.savedPage, page.order == source.pages.map(\.id) else { return nil }
        return .page(page)
    }

    func apply(_ request: NotebookRoutes.Request,
               admitted: @MainActor () -> Bool) async throws -> NotebookRoutes.Acknowledgment {
        guard case let .openPage(from, target) = request, committedLocation == .page(from),
              source.background(for: target) != nil else { return .refused }
        return try await turns.apply(request, admitted: admitted, decode: decode)
    }
}
