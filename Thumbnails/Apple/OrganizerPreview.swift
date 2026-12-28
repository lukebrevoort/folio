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
    let scheduler: ThumbnailScheduler
    private var sequence: UInt64?
    private var selectedBinding: UUID?
    private var window: (top: Double, height: Double, columns: Int)?

    init?(source: NotebookRoutes.Page, paper: CGSize, library: PDFLibrary<PDFPicker.Background>) {
        if let pdf = library.openedPDF {
            book = ThumbnailBook(imported: pdf)
        } else if library.current.writer !== library.ordinary.writer {
            guard let registered = ThumbnailBook(registered: library.current, source: source, paper: paper, mixed: library.mixedPDFs)
                else { return nil }
            book = registered
        } else {
            guard let ordinary = try? ThumbnailBook(ordinary: library.ordinary, paper: paper) else { return nil }
            book = ordinary
        }
        guard let scheduler = ThumbnailScheduler(source: source, book: book) else { return nil }
        self.scheduler = scheduler
        self.source = source
        self.paper = paper
    }

    // One viewport per mounted writer. Never let a late scroll from the
    // previous visit or opening displace the current visible set.
    func measure(_ props: [String: String]) {
        guard matches(props), props["pageId"] == source.pageID.uuidString,
              let serial = props["gridSequence"].flatMap(UInt64.init),
              sequence.map({ serial > $0 }) ?? true else { return }
        sequence = serial
        guard let top = props["gridTop"].flatMap(Double.init),
              let height = props["gridHeight"].flatMap(Double.init),
              let columns = props["gridColumns"].flatMap(Int.init) else {
            window = nil
            scheduler.update(visible: [])
            return
        }
        window = (top, height, columns)
        schedule()
    }

    // Exact can deliver the new paper size and window before the card
    // views. The selected card is always mounted, even when scrolled away.
    // Let its slot enter the queue before any other card can start.
    func bound(_ page: UUID, id: UUID) {
        guard page == source.pageID else { return }
        selectedBinding = id
        schedule()
    }

    func release(_ page: UUID, id: UUID) {
        scheduler.release(page, id: id)
        if selectedBinding == id {
            selectedBinding = nil
            scheduler.update(visible: [])
        }
    }

    private func schedule() {
        guard selectedBinding != nil, let window else { return }
        scheduler.update(scrollTop: window.top, clientHeight: window.height, columns: window.columns)
    }

    func matches(_ props: [String: String]) -> Bool {
        stamp == props["presentation"] && source.book.uuidString == props["bookId"] &&
            source.session.uuidString == props["visitId"] && String(source.revision) == props["sourceRevision"]
    }

    func retire() { scheduler.retire() }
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
        guard let live = current(), live.matches(props),
              live.source.pageID.uuidString == props["sourceId"],
              let id = props["pageId"].flatMap(UUID.init(uuidString:)),
              live.source.order.contains(id) else {
            clear()
            return
        }
        if owner === live, page == id { return }
        clear()
        owner = live
        page = id
        image.bind(page: id, in: live) { [weak self, weak live] in
            guard let self, let live, self.owner === live, self.page == id,
                  self.current() === live else { return nil }
            return live.book
        }
    }

    @MainActor
    private func clear() {
        image.retire()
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
