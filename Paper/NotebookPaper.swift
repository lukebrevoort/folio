import Foundation

enum PaperStyle: String, CaseIterable {
    case blank, ruled, grid, dot
}

/// Keep one alongside WriterNavigation. All calls run under the writer's input fence.
@MainActor
final class NotebookPaper {
    enum Failure: Error { case unavailable, stale, unreadable }

    struct Selection {
        fileprivate let id = UUID()
        let page: NotebookRoutes.Page
        let style: PaperStyle
        // Cached for drawing only. A recycled surface must drop the old underlay.
        func pattern(book: UUID, visit: UUID, viewport: PaperViewport) -> PaperPattern? {
            guard page.book == book, page.session == visit, page.pageID == viewport.pageID else { return nil }
            return PaperPattern(style: style, frame: viewport.frame)
        }
    }

    private let navigation: WriterNavigation
    private var pending: UUID?

    init(_ navigation: WriterNavigation) { self.navigation = navigation }

    private func current() throws -> NotebookRoutes.Page {
        guard !Task.isCancelled, !navigation.routes.busy, !navigation.routes.needsRecovery,
              case let .page(page) = navigation.committedLocation,
              navigation.state(saving: false, mounted: false, strokes: 0, swipe: false)["fixedPages"] as? Bool == false
        else { throw Failure.unavailable }
        return page
    }

    private static func file(_ page: NotebookRoutes.Page, _ directory: URL) -> URL {
        directory.appendingPathComponent("folio-paper-\(page.pageID.uuidString).v1")
    }

    private static func record(_ page: NotebookRoutes.Page, _ style: PaperStyle) -> Data {
        Data("FolioPaper/1 \(page.book) \(page.pageID) \(style.rawValue)\n".utf8)
    }

    static func read(_ page: NotebookRoutes.Page, in directory: URL) throws -> PaperStyle {
        let url = file(page, directory)
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber, size.uint64Value <= 128
            else { throw Failure.unreadable }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .blank
        }
        let data = try Data(contentsOf: url)
        guard let style = PaperStyle.allCases.first(where: { record(page, $0) == data })
        else { throw Failure.unreadable }
        return style
    }

    static func duplicate(_ style: PaperStyle, to page: NotebookRoutes.Page, in directory: URL) throws {
        let url = file(page, directory)
        try record(page, style).write(to: url, options: .withoutOverwriting)
        guard try read(page, in: directory) == style else { throw Failure.unreadable }
    }

    func displayed() throws -> Selection {
        let page = try current()
        return Selection(page: page, style: try Self.read(page, in: navigation.writer.paperDirectory))
    }

    func begin() throws -> Selection {
        pending = nil
        let selection = try displayed()
        pending = selection.id
        return selection
    }

    func cancel(_ selection: Selection) {
        if pending == selection.id { pending = nil }
    }

    func apply(_ style: PaperStyle, to selection: Selection) throws {
        guard pending == selection.id else { throw Failure.stale }
        pending = nil
        let page = try current()
        guard page == selection.page, try Self.read(page, in: navigation.writer.paperDirectory) == selection.style else { throw Failure.stale }
        guard style != selection.style else { return }
        try Task.checkCancellation()
        try Self.record(page, style).write(to: Self.file(page, navigation.writer.paperDirectory), options: .atomic)
    }
}
