#if os(iOS)
import Foundation
import PencilKit
import UIKit
import UIKit.UIGestureRecognizerSubclass

final class FolioInkModule: ExactModule {
    override class var views: [String: ExactNativeFactory] {
        ["folio-ink": ExactNativeFactory(for: FolioInkModule.self) { module, props, events in
            try FolioInk(module: module, props: props, events: events)
        }]
    }

    @MainActor fileprivate private(set) var notebook: InkNotebook?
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
            viewportChanged()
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
            if op == "viewport" {
                reply.send(surface?.zoomState ?? ["ticket": "", "magnification": 1.0, "disabled": true])
                return
            }
            if op == "zoom" {
                guard let page = (request["page"] as? String).flatMap(UUID.init(uuidString:)),
                      let ticket = request["ticket"] as? String, let command = request["command"] as? String,
                      !closed, acceptsInk(on: page), let surface else {
                    reply.send(["ok": false])
                    return
                }
                reply.send(["ok": surface.zoom(command, ticket: ticket, page: page)])
                return
            }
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
    fileprivate func edited(_ archive: Data, pageID: UUID) {
        guard let notebook, let edit = notebook.pages.replace(archive, on: pageID) else { return }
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
    fileprivate func turn(_ turn: InkNavigation.Turn, from source: InkSurface, navigation: InkNavigation) {
        guard !closed, source === surface, source.navigation === navigation,
              acceptsInk(on: turn.source.pageID), source.allowsTransition else { return }
        source.capture()
        guard notebook?.pages.pendingPageIDs.isEmpty == true else { return }
        inputLocks += 1
        source.updateInput(preservingReleasedTurn: true)
        enqueue { [self] result in
            defer {
                inputLocks -= 1
                surface?.updateInput()
                changed()
            }
            guard let notebook = try? result.get() else { return }
            // A detached canvas, competing operation or late stroke invalidates this turn.
            _ = try? await navigation.select(turn, in: notebook, validate: { _ = try decodeDrawing($0) }) {
                guard !self.closed, self.inputLocks == 1, self.surface === source,
                      source.navigation === navigation, source.canvasMounted, source.allowsTransition,
                      source.bounds.size == navigation.writer.viewport.frame.size else { return false }
                source.capture()
                return true
            }
        }
    }

    @MainActor
    fileprivate func viewportChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closed else { return }
            self.context.changed("viewport")
        }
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

#if !targetEnvironment(simulator)
/// Observe a single direct contact without ever claiming recognition from PencilKit.
@MainActor
private final class PageContact: UIGestureRecognizer {
    private weak var owner: InkSurface?
    private weak var finger: UITouch?

    init(owner: InkSurface) {
        self.owner = owner
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, touches.count == 1, let touch = touches.first, touch.type == .direct,
              let owner, view === owner.currentCanvas else { state = .failed; return }
        finger = touch
        owner.fingerBegan(touch.location(in: owner))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let owner, let finger, owner.onPaper(finger.location(in: owner)) else {
            state = .failed
            return
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let owner, let finger, touches.contains(finger), view === owner.currentCanvas {
            owner.fingerEnded(finger.location(in: owner))
        }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }

    override func reset() {
        // Normal reset follows release. Only cancel contacts still tracked by this canvas.
        if let owner, view === owner.currentCanvas, owner.navigation?.trackingFinger == true {
            owner.cancelFinger()
        }
        finger = nil
        super.reset()
    }
}
#endif

private final class InkCanvas: PKCanvasView {
    private let pageUndoManager = UndoManager()
    override var undoManager: UndoManager? { pageUndoManager }
}

@MainActor
private final class InkSurface: UIView, PKCanvasViewDelegate {
    private let module: FolioInkModule
    private var canvas: PKCanvasView?
    private(set) var navigation: InkNavigation?
    private var retained: [UUID: PaperViewport] = [:]
    private var interaction: PaperViewport.Interaction?
    private var dragging = false
    private var pinching = false
    private var restoring = false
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
    private var usingTool = false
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
        if window == nil { stopNavigation() }
        module.viewportChanged()
        reportMountIfChanged()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutViewport()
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

    func updateInput(preservingReleasedTurn: Bool = false) {
        let acceptsInput = pageID.map { module.acceptsInk(on: $0) } == true && pageID == requestedID
        if !acceptsInput {
            if !preservingReleasedTurn && canvas?.isUserInteractionEnabled == true { stopNavigation() }
            capture()
            canvas?.resignFirstResponder()
        }
        canvas?.isUserInteractionEnabled = acceptsInput
    }

    func detach() {
        discardNavigation()
        capture()
        canvas?.delegate = nil
        module.detach(self)
    }

    func replaceDrawing(_ drawing: PKDrawing, pageID: UUID) {
        guard self.pageID == pageID else { return }
        install(drawing, pageID: pageID)
        updateInput()
    }

    private func install(_ drawing: PKDrawing, pageID: UUID) {
        discardNavigation()
        canvas?.delegate = nil
        canvas?.removeFromSuperview()
        usingTool = false
        settling = false
        settleGeneration += 1
        let next = InkCanvas(frame: bounds)
        next.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        next.backgroundColor = .clear
        #if targetEnvironment(simulator)
        next.drawingPolicy = .anyInput
        #else
        next.drawingPolicy = .pencilOnly
        next.addGestureRecognizer(PageContact(owner: self))
        #endif
        next.tool = tool
        next.drawing = drawing
        lastArchive = next.drawing.dataRepresentation()
        canvas = next
        self.pageID = pageID
        addSubview(next)
        layoutViewport()
        next.delegate = self
        reportMountIfChanged()
        toolNeedsUpdate = false
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        if canvasView === canvas {
            usingTool = true
            stopNavigation()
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
        capture()
        settleStroke()
        applyTool()
    }

    private func settleStroke() {
        settleGeneration += 1
        let generation = settleGeneration
        settling = true
        cancelFinger()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.settleGeneration == generation, !self.usingTool else { return }
            self.capture()
            self.settling = false
            self.setNeedsLayout()
        }
    }

    func capture() {
        guard let canvas, let pageID else { return }
        let archive = canvas.drawing.dataRepresentation()
        guard archive != lastArchive else { return }
        lastArchive = archive
        module.edited(archive, pageID: pageID)
    }

    private func applyTool() {
        guard !usingTool, toolNeedsUpdate, let canvas else { return }
        canvas.tool = tool
        toolNeedsUpdate = false
    }

    var currentCanvas: PKCanvasView? { canvas }

    var zoomState: [String: Any] {
        let writer = navigation?.writer
        return ["ticket": writer?.ticket ?? "", "magnification": Double(writer?.magnification ?? 1),
                "disabled": !canvasMounted || writer == nil]
    }

    private func discardNavigation() {
        if let writer = navigation?.writer {
            writer.detach()
            retained[writer.viewport.pageID] = writer.viewport
        }
        navigation = nil
        interaction = nil
        dragging = false
        pinching = false
    }

    private func layoutViewport() {
        guard let canvas, let pageID, let notebook = module.notebook, allowsTransition,
              bounds.width > 0, bounds.height > 0, !restoring else { return }
        if let writer = navigation?.writer {
            guard writer.viewport.frame.size != bounds.size else { return }
            stopNavigation()
            writer.resize(to: bounds.size)
            restoreViewport()
        } else {
            // Legacy archives have no paper metadata. Keep their coordinate space and include existing ink.
            let ink = canvas.drawing.bounds
            let paper = CGSize(width: max(bounds.width, ink.isEmpty ? 0 : ink.maxX.rounded(.up)),
                               height: max(bounds.height, ink.isEmpty ? 0 : ink.maxY.rounded(.up)))
            guard var viewport = retained[pageID] ?? PaperViewport(pageID: pageID, paper: paper, size: bounds.size)
            else { return }
            viewport.resize(to: bounds.size)
            navigation = InkNavigation(viewport: viewport, notebook: notebook)
            restoring = true
            viewport.configure(canvas)
            updatePanMinimum()
            restoring = false
        }
        module.viewportChanged()
    }

    private func updatePanMinimum() {
        #if !targetEnvironment(simulator)
        guard let canvas, let writer = navigation?.writer else { return }
        // Leave a single direct finger free for page turns at fit only.
        canvas.panGestureRecognizer.minimumNumberOfTouches = writer.magnification > 1 ? 1 : 2
        #endif
    }

    private func restoreViewport() {
        guard let canvas, let writer = navigation?.writer, allowsTransition, !restoring else { return }
        restoring = true
        writer.viewport.restore(canvas)
        updatePanMinimum()
        restoring = false
    }

    func zoom(_ command: String, ticket: String, page: UUID) -> Bool {
        guard page == pageID, canvasMounted, allowsTransition, let canvas,
              !canvas.isTracking, !canvas.isDecelerating, !canvas.isZooming,
              navigation?.writer.request(command, ticket: ticket) == true else { return false }
        restoreViewport()
        return true
    }

    private func stopNavigation() {
        guard let navigation else { return }
        navigation.cancelFinger()
        if let interaction, let canvas {
            navigation.writer.sample(interaction, scale: canvas.zoomScale, offset: canvas.contentOffset)
            navigation.writer.endNavigation(interaction, cancelled: false)
        }
        navigation.writer.interrupt()
        dragging = false
        pinching = false
        interaction = nil
        module.viewportChanged()
    }

    func onPaper(_ point: CGPoint) -> Bool {
        guard let frame = navigation?.writer.viewport.frame else { return false }
        let local = frame.paperPoint(point)
        return CGRect(origin: .zero, size: frame.paper).contains(local)
    }

    private var canTurn: Bool {
        guard allowsTransition, canvasMounted, let canvas, canvas.isUserInteractionEnabled,
              let writer = navigation?.writer, !canvas.isZooming, !canvas.isDragging,
              !canvas.isDecelerating, interaction == nil, canvas.zoomScale == writer.viewport.fitScale else {
            return false
        }
        return canvas.contentSize.width <= canvas.bounds.width
    }

    func fingerBegan(_ point: CGPoint) {
        guard canTurn, onPaper(point), let notebook = module.notebook else { return }
        navigation?.begin(point, in: notebook)
    }

    func cancelFinger() {
        guard let navigation else { return }
        let ticket = navigation.writer.ticket
        navigation.cancelFinger()
        if ticket != navigation.writer.ticket { module.viewportChanged() }
    }

    func fingerEnded(_ point: CGPoint) {
        guard let navigation, navigation.trackingFinger, canTurn, onPaper(point), let notebook = module.notebook else {
            cancelFinger()
            return
        }
        let turn = navigation.release(point, in: notebook)
        module.viewportChanged()
        if let turn { module.turn(turn, from: self, navigation: navigation) }
    }

    private func beginNavigation(_ scroll: UIScrollView) -> Bool {
        guard scroll === canvas, canvasMounted, allowsTransition, !restoring,
              let navigation else { return false }
        navigation.cancelFinger()
        let touches = max(scroll.panGestureRecognizer.numberOfTouches,
                          scroll.pinchGestureRecognizer?.numberOfTouches ?? 0)
        guard touches == 1 || touches == 2 else { return false }
        interaction = navigation.writer.beginNavigation(session: navigation.session,
                                                         contact: touches == 2 ? .twoFingers : .finger)
        return interaction != nil
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        if beginNavigation(scrollView) { dragging = true }
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        if beginNavigation(scrollView) { pinching = true }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === canvas, !restoring, let interaction else { return }
        navigation?.writer.sample(interaction, scale: scrollView.zoomScale, offset: scrollView.contentOffset)
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard scrollView === canvas, let canvas, interaction != nil, !restoring else { return }
        scrollViewDidScroll(scrollView)
        navigation?.writer.viewport.centerPaper(canvas)
    }

    private func finishNavigation(_ scroll: UIScrollView) {
        guard !pinching, !dragging, let interaction else { return }
        scrollViewDidScroll(scroll)
        navigation?.writer.endNavigation(interaction, cancelled: false)
        self.interaction = nil
        updatePanMinimum()
        module.viewportChanged()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === canvas, !decelerate else { return }
        dragging = false
        finishNavigation(scrollView)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === canvas else { return }
        dragging = false
        finishNavigation(scrollView)
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard scrollView === canvas else { return }
        pinching = false
        finishNavigation(scrollView)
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
