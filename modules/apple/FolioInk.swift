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
    fileprivate func attach(_ surface: InkSurface) { self.surface = surface }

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
    fileprivate func mount(_ next: InkSurface, props: [String: String]) throws {
        // Validate first. A rejected replacement must not split a live stroke
        // into two undo steps. Only then transfer any unreported final drawing.
        try next.setProps(props)
        if let final = surface?.capture() {
            next.replaceDrawing(final.drawing, pageID: final.page)
        }
        surface?.retire()
        attach(next)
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
    fileprivate func edited(_ archive: Data, pageID: UUID, from sender: InkSurface) {
        guard surface === sender, let notebook, notebook.active == pageID,
              let edit = notebook.pages.replace(archive, on: pageID) else { return }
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
            try module.mount(surface, props: props)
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
    private enum Phase { case idle, drawing, erasing, rechecking, settlingErase }
    private var phase: Phase = .idle
    private var usingTool: Bool { phase == .drawing || phase == .erasing }
    private var settleGeneration = 0
    var allowsTransition: Bool { phase == .idle }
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

        if requestedID != pageID {
            let drawing = try decodeDrawing(snapshot.archive)
            capture()
            install(drawing, pageID: requestedID)
        }

        applyTool()
        updateInput()
    }

    func updateInput() {
        // Selection can round-trip before Exact delivers the next props. Force
        // that update to reload the page instead of reusing the disabled canvas.
        if let pageID, module.selected(pageID) == nil {
            disconnectCanvas()
            self.pageID = nil
        }
        let acceptsInput = pageID.map { module.acceptsInk(on: $0) } == true && pageID == requestedID
        if !acceptsInput {
            // A transient props mismatch is not the end of the current erase.
            if phase != .erasing && phase != .settlingErase { capture() }
            canvas?.resignFirstResponder()
        }
        canvas?.isUserInteractionEnabled = acceptsInput
    }

    private func disconnectCanvas() {
        canvas?.delegate = nil
        canvas?.isUserInteractionEnabled = false
        phase = .idle
        settleGeneration += 1
    }

    func retire() {
        retired = true
        disconnectCanvas()
    }

    func detach() {
        capture()
        retire()
        module.detach(self)
    }

    func replaceDrawing(_ drawing: PKDrawing, pageID: UUID) {
        guard self.pageID == pageID else { return }
        install(drawing, pageID: pageID)
        updateInput()
    }

    private func install(_ drawing: PKDrawing, pageID: UUID) {
        disconnectCanvas()
        canvas?.removeFromSuperview()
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

    private func current(_ sender: PKCanvasView) -> Bool {
        !retired && pageID != nil && sender === canvas
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        guard current(canvasView), canvasView.isUserInteractionEnabled, !usingTool else { return }
        // A new contact owns its own Undo step, even before the queued read runs.
        if phase == .settlingErase { capture() }
        phase = canvasView.tool is PKEraserTool ? .erasing : .drawing
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard current(canvasView), !usingTool, phase != .settlingErase else { return }
        capture()
        settleStroke(.rechecking)
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        guard current(canvasView), phase != .settlingErase else { return }
        // A partial erase can revert at settlement. Staging it now would discard Redo.
        if phase == .erasing {
            settleStroke(.settlingErase)
        } else {
            capture()
            settleStroke(.rechecking)
        }
        applyTool()
    }

    private func settleStroke(_ next: Phase) {
        settleGeneration += 1
        let generation = settleGeneration
        phase = next
        DispatchQueue.main.async { [weak self] in
            guard let self, self.settleGeneration == generation, !self.usingTool else { return }
            self.capture()
            self.phase = .idle
        }
    }

    @discardableResult
    func capture() -> (page: UUID, drawing: PKDrawing)? {
        guard let canvas, let pageID else { return nil }
        let drawing = canvas.drawing
        let archive = drawing.dataRepresentation()
        guard archive != lastArchive else { return nil }
        lastArchive = archive
        module.edited(archive, pageID: pageID, from: self)
        return (pageID, drawing)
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
