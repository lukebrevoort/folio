import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// A scene-local lease on one committed writer. The images never own the
/// notebook or open a second writer. No bitmap or archive goes through Exact.
@MainActor
final class OrganizerPresentation {
    let stamp = UUID().uuidString
    let source: NotebookRoutes.Page
    let paper: CGSize
    let book: ThumbnailBook
    private var tiles = [ObjectIdentifier: () -> Void]()

    init?(source: NotebookRoutes.Page, paper: CGSize, library: PDFLibrary<PDFPicker.Background>) {
        if let pdf = library.openedPDF {
            book = ThumbnailBook(imported: pdf)
        } else {
            guard let ordinary = try? ThumbnailBook(ordinary: library.ordinary, paper: paper) else { return nil }
            book = ordinary
        }
        guard book.id == source.book, book.session == source.session else { return nil }
        self.source = source
        self.paper = paper
    }

    func bind(_ tile: OrganizerThumbnail) {
        tiles[ObjectIdentifier(tile)] = { [weak tile] in tile?.retire() }
    }

    func release(_ tile: OrganizerThumbnail) {
        tiles.removeValue(forKey: ObjectIdentifier(tile))
        tile.retire()
    }

    func retire() {
        for clear in tiles.values { clear() }
        tiles.removeAll()
    }
}

/// Only the image is a native child. Selection, focus and the current marker
/// belong to the existing Pages button, including when a record cannot render.
final class OrganizerTile: ExactNativeInstance {
    typealias Current = @MainActor () -> OrganizerPresentation?
    private let image: OrganizerThumbnail
    private let current: Current
    @MainActor private weak var owner: OrganizerPresentation?
    @MainActor private var page: UUID?
    @MainActor private var destroyed = false

    init(props: [String: String], events: ExactNativeEvents, current: @escaping Current) {
        self.current = current
        image = MainActor.assumeIsolated {
            let view = OrganizerThumbnail(frame: .zero)
            view.isAccessibilityElement = false
            view.isUserInteractionEnabled = false
            return view
        }
        super.init(events: events)
        MainActor.assumeIsolated { update(props) }
    }

    override var view: ExactNativeView { image }

    override func setProps(_ props: [String: String]) throws {
        MainActor.assumeIsolated { update(props) }
    }

    @MainActor
    private func update(_ props: [String: String]) {
        guard !destroyed else { return }
        guard let live = current(), live.stamp == props["presentation"],
              live.source.book.uuidString == props["bookId"],
              live.source.session.uuidString == props["visitId"],
              live.source.pageID.uuidString == props["sourceId"],
              String(live.source.revision) == props["sourceRevision"],
              let id = props["pageId"].flatMap(UUID.init(uuidString:)),
              live.source.order.contains(id) else {
            clear()
            return
        }
        if owner === live, page == id { return }
        clear()
        owner = live
        page = id
        live.bind(image)
        image.bind(page: id) { [weak self, weak live] in
            guard let self, let live, self.owner === live, self.page == id,
                  self.current() === live else { return nil }
            return live.book
        }
    }

    @MainActor
    private func clear() {
        owner?.release(image)
        owner = nil
        page = nil
    }

    override func destroy() {
        MainActor.assumeIsolated {
            destroyed = true
            clear()
        }
    }
}
