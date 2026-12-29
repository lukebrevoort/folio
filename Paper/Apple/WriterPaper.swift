import Foundation
#if canImport(UIKit)
import UIKit
import PencilKit
#endif

/// One instance per writer navigation owner. Cached display does not confer
/// permission to change a page. A fresh opening owns a one-use choice.
@MainActor
final class PaperChoices {
    private let paper: NotebookPaper
    private weak var sheet: NotebookUnderlay?
    private var issued: NotebookRoutes.Page?
    private var opened: NotebookPaper.Selection?
    private var ticket = ""
    private var failed = false

    init(_ owner: WriterNavigation) { paper = NotebookPaper(owner) }

    func retire() {
        cancel()
        sheet?.selection = nil
        sheet = nil
        issued = nil
        failed = false
    }

    var isChoosing: Bool { opened != nil }

    func cancel() {
        if let opened { paper.cancel(opened) }
        opened = nil
        ticket = ""
    }

    func present(_ view: NotebookUnderlay, page: NotebookRoutes.Page, state: inout [String: Any]) {
        guard view.matches(page) else { retire(); return }
        if sheet !== view {
            retire()
            sheet = view
            load(view)
        }
        if issued != page {
            cancel()
            issued = page
        }
        guard !failed, let style = view.selection?.style else {
            if state["error"] as? String == "" {
                state["error"] = "Paper could not be read. You can still write on this page."
            }
            return
        }
        if ticket.isEmpty { ticket = UUID().uuidString }
        state["paperStyle"] = style.rawValue
        state["paperTicket"] = ticket
        state["paperChoosing"] = opened != nil
    }

    private func load(_ view: NotebookUnderlay) {
        view.selection = try? paper.displayed()
        failed = view.selection == nil
    }

    func accepts(_ token: String, action: String, view: NotebookUnderlay, page: NotebookRoutes.Page) -> Bool {
        guard sheet === view, view.matches(page), page == issued,
              !token.isEmpty, ticket == token, !failed else { return false }
        return opened == nil ? action == "begin" : action == "cancel" || PaperStyle(rawValue: action) != nil
    }

    // Synchronous inside the writer fence, after rechecking the live canvas.
    func choose(_ action: String, on view: NotebookUnderlay) throws {
        ticket = ""
        if action == "cancel" { cancel(); return }
        do {
            if action == "begin" {
                let selection = try paper.begin()
                opened = selection
                view.selection = selection
                return
            }
            guard let current = opened, let style = PaperStyle(rawValue: action) else {
                throw NotebookPaper.Failure.stale
            }
            opened = nil
            try paper.apply(style, to: current)
            load(view)
            if failed { throw NotebookPaper.Failure.unreadable }
        } catch {
            cancel()
            load(view)
            throw error
        }
    }
}

/// Lives below exactly one ordinary canvas. Sample its current transform
/// without changing the scroll position, zoom, gesture owner or drawing.
@MainActor
final class NotebookUnderlay: UIView {
    private weak var canvas: PKCanvasView?
    private let book, visit, page: UUID
    var selection: NotebookPaper.Selection? { didSet { setNeedsDisplay() } }

    init(canvas: PKCanvasView, book: UUID, visit: UUID, page: UUID) {
        self.canvas = canvas
        self.book = book
        self.visit = visit
        self.page = page
        super.init(frame: canvas.bounds)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
        canvas.isOpaque = false
        #if canImport(UIKit)
        isAccessibilityElement = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: NotebookUnderlay, _: UITraitCollection) in
            view.setNeedsDisplay()
        }
        #endif
    }

    required init?(coder: NSCoder) { nil }

    func matches(_ source: NotebookRoutes.Page) -> Bool {
        source.book == book && source.pageID == page && source.session == visit
    }

    func pattern() -> PaperPattern? {
        guard let canvas, let selection, canvas.bounds.size == bounds.size,
              let window, canvas.window === window, !canvas.isHidden,
              canvas.zoomScale.isFinite, canvas.zoomScale > 0 else { return nil }
        // The original notebook has no separate fixed paper dimensions.
        // Its unscaled viewport is the minimum extent of the finite sheet.
        let size = bounds.size
        let extent = CGSize(width: max(size.width, canvas.contentSize.width / canvas.zoomScale),
                            height: max(size.height, canvas.contentSize.height / canvas.zoomScale))
        guard let base = PaperViewport(pageID: page, paper: extent, size: size),
              let live = base.measured(size: size, scale: canvas.zoomScale, offset: canvas.contentOffset)
        else { return nil }
        return selection.pattern(book: book, visit: visit, viewport: live)
    }

    func paintFit() -> Bool {
        guard let pattern = pattern(), pattern.scale == 1, pattern.clip == bounds else { return false }
        #if canImport(UIKit)
        paintedFit = false
        setNeedsDisplay()
        layer.displayIfNeeded()
        return paintedFit
        #else
        return true
        #endif
    }

    #if canImport(UIKit)
    private var paintedFit = false
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let pattern = pattern() else { return }
        pattern.draw(in: context, dark: traitCollection.userInterfaceStyle == .dark)
        paintedFit = pattern.scale == 1 && pattern.clip == bounds
    }
    #endif
}
