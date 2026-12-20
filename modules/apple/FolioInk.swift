#if os(iOS)
import Foundation
import PencilKit
import UIKit

final class FolioInkModule: ExactModule {
    override class var views: [String: ExactNativeFactory] {
        ["folio-ink": ExactNativeFactory(for: FolioInkModule.self) { module, props, events in
            try FolioInk(module: module, props: props, events: events)
        }]
    }

    @MainActor private var notebook: InkNotebook?
    @MainActor private var tail: Task<Void, Never>?
    @MainActor private var savingPage: UUID?
    @MainActor private var closed = false
    @MainActor private var inputLocks = 0
    @MainActor private weak var surface: InkSurface?

    @MainActor
    fileprivate func attach(_ surface: InkSurface) {
        let flushedErase = self.surface?.retire() == true
        self.surface = surface
        // Validation installed the replacement before the old owner could
        // flush a completed erase or observe a silent restoration.
        if flushedErase { surface.reloadSelectedDrawing() }
    }

    @MainActor
    fileprivate func detach(_ surface: InkSurface) {
        if self.surface === surface {
            self.surface = nil
            canvasChanged()
        }
    }

    @MainActor
    fileprivate func selected(_ id: UUID) -> InkPages.Snapshot? {
        guard notebook?.active == id else { return nil }
        return notebook?.pages.snapshot(for: id)
    }

    @MainActor
    fileprivate func acceptsInk(on id: UUID) -> Bool {
        inputLocks == 0 && selected(id) != nil
    }

    @MainActor
    private func enqueue(_ operation: @escaping @MainActor (Result<InkNotebook, Error>) async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            do {
                if notebook == nil {
                    let opened = try InkNotebook(directory: context.data)
                    try await opened.resume(blank: PKDrawing().dataRepresentation())
                    if let id = opened.active {
                        let page = try await opened.pages.open(id)
                        _ = try decodeDrawing(page.archive)
                    }
                    notebook = opened
                }
                if let notebook { await operation(.success(notebook)) }
            } catch {
                await operation(.failure(error))
            }
        }
    }

    override func later(_ request: [String: Any], reply: ExactReply) {
        MainActor.assumeIsolated {
            let op = request["op"] as? String
            if op == "state", let notebook {
                reply.send(notebook.state(saving: savingPage != nil, canvasMounted: surface?.canvasMounted == true,
                                              visibleStrokeCount: surface?.visibleStrokeCount ?? 0))
                return
            }
            let id = (request["page"] as? String).flatMap(UUID.init(uuidString:))
            let tool = PenSettings(request: request["tool"])
            let pausesInk = ["newPage", "openPage", "undo", "redo"].contains(op ?? "")
            if pausesInk {
                if surface?.allowsTransition == false {
                    reply.send(["ok": false, "error": "Finish the current stroke and try again."])
                    return
                }
                surface?.capture()
                inputLocks += 1
                surface?.updateInput()
            }
            enqueue { [self] session in
                defer {
                    if pausesInk {
                        inputLocks -= 1
                        surface?.updateInput()
                    }
                }
                do {
                    let notebook = try session.get()
                    if op == "state" {
                        reply.send(notebook.state(saving: false, canvasMounted: surface?.canvasMounted == true,
                                              visibleStrokeCount: surface?.visibleStrokeCount ?? 0))
                    } else if let op, let id {
                        try await perform(op, pageID: id, tool: tool, notebook: notebook)
                        reply.send(["ok": true, "error": ""])
                    } else {
                        reply.send(["ok": false, "error": "Missing writing action or page."])
                    }
                } catch {
                    if op == "state" {
                        reply.fail("Folio couldn’t open its local notebook.")
                    } else {
                        let message = error is InkNotebookError
                            ? "Retry the unsaved ink before leaving this page."
                            : (error as? WritingRefusal)?.message ?? "Folio couldn’t save that change."
                        reply.send(["ok": false, "error": message])
                    }
                }
            }
        }
    }

    override func destroy() { MainActor.assumeIsolated { closed = true } }

    @MainActor
    private func perform(_ op: String, pageID: UUID, tool: PenSettings?, notebook: InkNotebook) async throws {
        if op == "openPage" {
            guard notebook.contains(pageID) else { throw WritingRefusal("That page is unavailable.") }
            let page = try await notebook.pages.open(pageID)
            _ = try decodeDrawing(page.archive)
            try notebook.select(pageID)
            surface?.updateInput()
            changed()
            return
        }
        guard notebook.active == pageID else { throw WritingRefusal("That page is no longer selected.") }
        switch op {
        case "newPage":
            try await notebook.create(blank: PKDrawing().dataRepresentation())
            surface?.updateInput()
            changed()
        case "undo", "redo":
            let edit = op == "undo" ? notebook.pages.undo(on: pageID) : notebook.pages.redo(on: pageID)
            if let edit, let page = notebook.pages.snapshot(for: pageID) {
                surface?.replaceDrawing(try decodeDrawing(page.archive), pageID: pageID)
                try await persist(edit, in: notebook)
            }
        case "retry":
            let pending = notebook.pages.pendingPageIDs
            guard !pending.isEmpty else { throw WritingRefusal("There is no current unsaved edit to retry.") }
            for id in pending {
                try await saving(id) {
                    guard try await notebook.pages.retry(id) else {
                        throw WritingRefusal("A newer edit needs saving. Try again.")
                    }
                }
            }
        case "saveTool":
            guard let tool else { throw WritingRefusal("Invalid pen settings.") }
            try notebook.updateTool(tool)
            changed()
        default:
            throw WritingRefusal("Unknown writing action.")
        }
    }

    @MainActor
    fileprivate func beginErase(on id: UUID) -> InkPages.Erase? {
        notebook?.pages.beginErase(on: id)
    }

    @MainActor
    fileprivate func edited(_ archive: Data, pageID: UUID, erase: InkPages.Erase?) {
        guard let notebook, let edit = notebook.pages.replace(archive, on: pageID, erase: erase) else { return }
        // Stage callback bytes immediately, even if a prior operation is suspended on disk.
        enqueue { [self] _ in
            try? await persist(edit, in: notebook)
        }
    }

    @MainActor
    private func persist(_ edit: InkPages.Edit, in notebook: InkNotebook) async throws {
        try await saving(edit.pageID) {
            guard try await notebook.pages.persist(edit) else { throw WritingRefusal("That edit was superseded.") }
        }
    }

    @MainActor
    private func saving(_ pageID: UUID, _ write: () async throws -> Void) async throws {
        savingPage = pageID
        changed()
        defer {
            savingPage = nil
            changed()
        }
        try await write()
    }

    @MainActor
    fileprivate func canvasChanged() {
        DispatchQueue.main.async { [weak self] in self?.changed() }
    }

    @MainActor
    private func changed() {
        if !closed { context.changed("writing") }
    }
}

let exactModule: ExactModule.Type = FolioInkModule.self

private struct WritingRefusal: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

private func decodeDrawing(_ data: Data) throws -> PKDrawing {
    if data.isEmpty { return PKDrawing() }
    return try PKDrawing(data: data)
}

private final class FolioInk: ExactNativeInstance {
    private let surface: InkSurface

    init(module: FolioInkModule, props: [String: String], events: ExactNativeEvents) throws {
        surface = try MainActor.assumeIsolated {
            let surface = InkSurface(module: module)
            try surface.setProps(props)
            module.attach(surface)
            return surface
        }
        super.init(events: events)
    }

    override var view: ExactNativeView { surface }

    override func setProps(_ props: [String: String]) throws {
        try MainActor.assumeIsolated { try surface.setProps(props) }
    }

    override func destroy() {
        MainActor.assumeIsolated { surface.detach() }
    }
}

private final class InkCanvas: PKCanvasView {
    private let pageUndoManager = UndoManager()
    override var undoManager: UndoManager? { pageUndoManager }
}

@MainActor
private final class InkSurface: UIView, PKCanvasViewDelegate {
    private let module: FolioInkModule
    private var canvas: PKCanvasView?
    var canvasMounted: Bool {
        guard let canvas, let pageID, pageID == requestedID, module.selected(pageID) != nil else { return false }
        return canvas.window != nil && !isHidden && !canvas.isHidden
            && canvas.bounds.width > 0 && canvas.bounds.height > 0
    }
    var visibleStrokeCount: Int { canvasMounted ? canvas?.drawing.strokes.count ?? 0 : 0 }
    private var reportedMountedPage: UUID?
    private var pageID: UUID?
    private var requestedID: UUID?
    private var lastArchive: Data?
    private var retired = false
    private var usingTool = false
    private var erasing: Bool { usingTool && canvas?.tool is PKEraserTool }
    private var erase: InkPages.Erase?
    private var eraseStart: PKDrawing?
    private var settling = false
    private var settleGeneration = 0
    var allowsTransition: Bool { !usingTool && !settling }
    private var style: [String: String] = [:]
    private var toolNeedsUpdate = false
    private var tool: any PKTool = PKInkingTool(.pen, color: .black, width: 3)

    init(module: FolioInkModule) {
        self.module = module
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        reportMountIfChanged()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        reportMountIfChanged()
    }

    private func reportMountIfChanged() {
        // The view can replace one attached canvas with another in a render pass.
        // Publish the new page even when attachment stayed true across the swap.
        let mountedPage = canvasMounted ? pageID : nil
        guard mountedPage != reportedMountedPage else { return }
        reportedMountedPage = mountedPage
        module.canvasChanged()
    }

    func setProps(_ props: [String: String]) throws {
        guard !retired else { return }
        defer { reportMountIfChanged() }
        requestedID = props["pageId"].flatMap(UUID.init(uuidString:))
        guard let requestedID, let snapshot = module.selected(requestedID) else {
            updateInput()
            return
        }

        let nextStyle = props.filter { ["inkTool", "penColor", "penWidth"].contains($0.key) }
        if style != nextStyle {
            tool = try Self.makeTool(nextStyle)
            style = nextStyle
            toolNeedsUpdate = true
        }

        if requestedID != pageID || canvas == nil {
            let drawing = try decodeDrawing(snapshot.archive)
            capture()
            install(drawing, pageID: requestedID)
        }

        applyTool()
        updateInput()
    }

    func updateInput() {
        let acceptsInput = pageID.map { module.acceptsInk(on: $0) } == true && pageID == requestedID
        if !acceptsInput {
            // Capture a late Pen sample before disconnecting. capture() rejects
            // an unfinished erase, even during a deferred switch back to Pen.
            capture()
            // A temporary lock alone leaves an idle Eraser on its current page.
            if let pageID, canvas?.tool is PKEraserTool || erase != nil,
               erasing || module.selected(pageID) == nil {
                disconnectCanvas()
            }
            canvas?.resignFirstResponder()
        } else if canvas == nil, !retired, let pageID, let snapshot = module.selected(pageID),
                  let drawing = try? decodeDrawing(snapshot.archive) {
            // A → B → A can finish before the host sends any new props.
            install(drawing, pageID: pageID)
        }
        canvas?.isUserInteractionEnabled = acceptsInput
    }

    @discardableResult
    func retire() -> Bool {
        retired = true
        // An installed Eraser alone is insufficient. Pen may have just ended
        // and still have a final drawing to capture after a queued tool switch.
        let ended = erase != nil && !usingTool
        if ended { capture() }
        if erasing || ended { disconnectCanvas() }
        return ended
    }

    func reloadSelectedDrawing() {
        guard let pageID, let snapshot = module.selected(pageID),
              let drawing = try? decodeDrawing(snapshot.archive) else { return }
        replaceDrawing(drawing, pageID: pageID)
    }

    func detach() {
        retire()
        capture()
        canvas?.delegate = nil
        module.detach(self)
    }

    func replaceDrawing(_ drawing: PKDrawing, pageID: UUID) {
        guard self.pageID == pageID else { return }
        install(drawing, pageID: pageID)
        updateInput()
    }

    private func disconnectCanvas() {
        let old = canvas
        canvas = nil
        erase = nil
        eraseStart = nil
        usingTool = false
        settling = false
        settleGeneration += 1
        old?.delegate = nil
        old?.isUserInteractionEnabled = false
        old?.removeFromSuperview()
    }

    private func install(_ drawing: PKDrawing, pageID: UUID) {
        disconnectCanvas()
        let next = InkCanvas(frame: bounds)
        next.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        next.backgroundColor = .clear
        #if targetEnvironment(simulator)
        next.drawingPolicy = .anyInput
        #else
        next.drawingPolicy = .pencilOnly
        #endif
        next.tool = tool
        next.drawing = drawing
        lastArchive = next.drawing.dataRepresentation()
        canvas = next
        self.pageID = pageID
        next.delegate = self
        addSubview(next)
        reportMountIfChanged()
        toolNeedsUpdate = false
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        guard canvasView === canvas, !usingTool else { return }
        if erase != nil { capture() }
        erase = nil
        eraseStart = nil
        usingTool = true
        // Begin itself may arrive after replacement or while input is locked.
        if erasing {
            guard !retired, canvasView.isUserInteractionEnabled, let pageID else {
                disconnectCanvas()
                return
            }
            erase = module.beginErase(on: pageID)
            if let erase { eraseStart = try? decodeDrawing(erase.original) }
        }
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard canvasView === canvas, !usingTool else { return }
        capture()
        settleStroke()
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        guard canvasView === canvas else { return }
        usingTool = false
        // Read the erase on the existing queued pass. A later restoration
        // can still retract it until a new contact or canvas takes over.
        if erase == nil { capture() }
        settleStroke()
        applyTool()
    }

    private func settleStroke() {
        settleGeneration += 1
        let generation = settleGeneration
        settling = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.settleGeneration == generation, !self.usingTool else { return }
            self.capture()
            self.settling = false
        }
    }

    func capture() {
        guard !erasing, let canvas, let pageID else { return }
        let drawing = canvas.drawing
        var archive = drawing.dataRepresentation()
        #if canImport(UIKit)
        // PencilKit can re-encode the same drawing. Preserve the page's
        // original archive when the drawing itself has been restored.
        if let erase, drawing == eraseStart { archive = erase.original }
        #endif
        guard archive != lastArchive else { return }
        lastArchive = archive
        module.edited(archive, pageID: pageID, erase: erase)
    }

    private func applyTool() {
        guard !usingTool, toolNeedsUpdate, let canvas else { return }
        canvas.tool = tool
        toolNeedsUpdate = false
    }

    private static func makeTool(_ props: [String: String]) throws -> any PKTool {
        let kind = props["inkTool"] ?? "pen"
        switch kind {
        case "eraser": return PKEraserTool(.vector)
        case "lasso": return PKLassoTool()
        case "pen", "marker":
            guard let rgb = PenSettings.rgb(props["penColor"] ?? PenSettings.initial.color),
                  let size = Double(props["penWidth"] ?? "2.5"), (0.5...12).contains(size) else {
                throw ExactNativeRefusal("Invalid Folio ink color or width.")
            }
            let color = UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                                green: CGFloat((rgb >> 8) & 255) / 255,
                                blue: CGFloat(rgb & 255) / 255, alpha: 1)
            let ink: PKInkingTool.InkType = kind == "pen" ? .pen : .marker
            let allowed = ink.validWidthRange
            let width = min(max(CGFloat(size), allowed.lowerBound), allowed.upperBound)
            return PKInkingTool(ink, color: color, width: width)
        default:
            throw ExactNativeRefusal("Unknown Folio ink tool.")
        }
    }
}
#else
let exactModule: ExactModule.Type = ExactModule.self
#endif
