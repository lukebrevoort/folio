@main @MainActor private struct Probe {
    private let module = FolioInkModule(context: ExactModuleContext(
        URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)))
    private var instance: ExactNativeInstance?
    private var currentProps = [String: String]()
    private var canvas: PKCanvasView? { instance?.view.subviews.last as? PKCanvasView }
    // Retain the real instance and its original delegate independently of
    // the web host to simulate events already enqueued at retirement.
    private var held: (view: ExactNativeInstance, canvas: PKCanvasView, delegate: any PKCanvasViewDelegate)?
    private var finger: (recognizer: UIGestureRecognizer, touch: UITouch)?

    static func main() async throws {
        let tmp = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        precondition(FileManager.default.fileExists(atPath: tmp.appendingPathComponent(".synthetic-test").path))
        var probe = Probe()
        while let line = await Task.detached(operation: { readLine() }).value {
            let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
            let answer = try await probe.run(request)
            let data = try JSONSerialization.data(withJSONObject: ["response": answer, "notices": probe.module.context.changes])
            FileHandle.standardOutput.write(data + Data([10]))
        }
        probe.instance?.destroy()
        await probe.module.drainFixtureQueue()
        probe.module.destroy()
    }

    mutating func run(_ request: [String: Any]) async throws -> [String: Any] {
        switch request["fixture"] as? String {
        #if BOARD_ROUTE_TEST
        case "boardJump":
            guard let board = (request["board"] as? String).flatMap(UUID.init(uuidString:)),
                  let book = (request["book"] as? String).flatMap(UUID.init(uuidString:)),
                  let page = (request["page"] as? String).flatMap(UUID.init(uuidString:)),
                  let visit = (request["visit"] as? String).flatMap(UUID.init(uuidString:)) else { return ["ok":false] }
            let card = BoardLink(book:book,page:page,region:CGRect(x:-40,y:0,width:90,height:100))
            return ["ok":await module.followBoardLink(board,card,visit:visit)]
        #endif
        case "fitContact":
            guard let canvas, let phase = request["phase"] as? String else { return ["ok": false] }
            canvas.isDragging = phase == "pan"
            canvas.isZooming = phase == "zoom"
            canvas.isDecelerating = phase == "decelerate"
            canvas.drawingGestureRecognizer.numberOfTouches = phase == "draw" ? 1 : 0
            return ["ok": true]
        case "lockCost":
            return ["encodes": module.encodesPerLock()]
        case "feedback":
            await module.drainFixtureQueue()
            return ["requests": UISelectionFeedbackGenerator.requests]
        case "props":
            let props = request["props"] as! [String: String]
            currentProps = props
            if let instance { try instance.setProps(props) }
            else { instance = try type(of: module).views["folio-ink"]!.make(module, props) }
        case "detach":
            if instance !== held?.view { instance?.destroy() }
            instance = nil
        case "holdCanvas":
            guard held == nil, let instance, let canvas, let delegate = canvas.delegate,
                  canvas.isUserInteractionEnabled else { return ["ok": false] }
            held = (instance, canvas, delegate)
        case "replace":
            guard let old = held, old.view === instance else { return ["ok": false] }
            instance = try type(of: module).views["folio-ink"]!.make(module, currentProps)
        case "late":
            guard let old = held, old.view !== instance, !old.canvas.isUserInteractionEnabled else { return ["ok": false] }
            old.canvas.drawing.strokes.append(Mark("99", 99, 99))
            if request["destroy"] as? Bool == true {
                old.view.destroy()
                held = nil
            } else {
                old.delegate.canvasViewDrawingDidChange(old.canvas)
            }
        case "unreported":
            guard let canvas, canvas.isUserInteractionEnabled else { return ["ok": false] }
            canvas.drawing.strokes.append(Mark("69", 69, 69))
        case "tip":
            guard let tool = canvas?.tool as? PKInkingTool else { return ["tip": "other"] }
            return ["tip": String(describing: tool.inkType), "width": Double(tool.width)]
        case "inspect":
            return ["drawing": canvas.map { $0.drawing.strokes.map { Int($0.ink)! } } ?? [],
                    "input": canvas?.isUserInteractionEnabled == true]
        case "inputOwners":
            guard let canvas, let gestures = canvas.gestureRecognizers else { return ["ok": false] }
            return ["same": held?.canvas === canvas, "count": gestures.count,
                    "turn": gestures.first?.isEnabled == true, "draw": canvas.drawingGestureRecognizer.isEnabled,
                    "anyInput": canvas.drawingPolicy == .anyInput, "enabled": canvas.isUserInteractionEnabled]
        case "strokeBarriers":
            guard let canvas, let delegate = canvas.delegate,
                  let packet = request["packet"] as? Message else { return ["ok": false] }
            func available(_ during: String) -> Bool {
                var state: Message?, reply: Message?
                module.later(["op": "state"], reply: ExactReply { state = $0 })
                module.later(packet, reply: ExactReply { reply = $0 })
                precondition(state != nil && reply != nil, "unexpected queue hop at " + during)
                return state?["fingerTicket"] as? String != "" || reply?["ok"] as? Bool != false
            }
            canvas.drawingGestureRecognizer.numberOfTouches = 1
            let touching = available("touch")
            canvas.drawingGestureRecognizer.numberOfTouches = 0
            delegate.canvasViewDidBeginUsingTool(canvas)
            let using = available("begin")
            delegate.canvasViewDidEndUsingTool(canvas)
            let settling = available("end")
            await module.drainFixtureQueue()
            return ["touching": touching, "using": using, "settling": settling]
        case "reportStroke":
            guard let canvas, let delegate = canvas.delegate else { return ["ok": false] }
            delegate.canvasViewDrawingDidChange(canvas)
        case "holdTurn":
            guard finger == nil, let g = canvas?.gestureRecognizers?.first, g.isEnabled else { return ["ok": false] }
            let touch = UITouch()
            g.touchesBegan([touch], with: UIEvent(allTouches: [touch]))
            finger = (g, touch)
        case "releaseTurn":
            guard let (g, touch) = finger else { return ["ok": false] }
            let event = UIEvent(allTouches: [touch])
            touch.point.x -= 100
            if request["cancel"] as? Bool == true { g.touchesCancelled([touch], with: event) }
            g.touchesEnded([touch], with: event)
            g.reset()
            finger = nil
        case "layout":
            guard let view = instance?.view, let canvas, let w = request["width"] as? Double,
                  let h = request["height"] as? Double else { return ["ok": false] }
            view.bounds.size = CGSize(width: w, height: h)
            canvas.bounds.size = view.bounds.size
            view.layoutSubviews()
        case "viewport":
            guard let canvas, let owner = instance?.view as? InkSurface else { return ["ok": false] }
            // Supply scroll view samples only. The writer owns limits, input
            // arbitration and the mapping between screen and document points.
            if let zoom = request["zoom"] as? Double {
                // Use the canvas minimum directly, including fractional PDF fits.
                let scale = canvas.minimumZoomScale * zoom
                let factor = scale / canvas.zoomScale
                canvas.contentSize = CGSize(width: canvas.contentSize.width * factor,
                                            height: canvas.contentSize.height * factor)
                canvas.zoomScale = scale
                owner.scrollViewDidZoom(canvas)
            }
            if let x = request["x"] as? Double, let y = request["y"] as? Double {
                canvas.contentOffset = CGPoint(x: x, y: y)
                canvas.bounds.origin = canvas.contentOffset
                owner.scrollViewDidScroll(canvas)
            }
            return ["min": Double(canvas.minimumZoomScale), "max": Double(canvas.maximumZoomScale),
                    "scale": Double(canvas.zoomScale),
                    "offset": [Double(canvas.contentOffset.x), Double(canvas.contentOffset.y)],
                    "extent": [Double(canvas.contentSize.width), Double(canvas.contentSize.height)]]
        case "geometry":
            guard let canvas, let id = request["page"] as? String,
                  let page = UUID(uuidString: id), currentProps["pageId"] == id else { return ["ok": false] }
            let file = module.context.data.appendingPathComponent("folio-pages/\(page.uuidString).folio-page")
            let stored = try PropertyListDecoder().decode(StoredPage.self, from: Data(contentsOf: file))
            func marks(_ drawing: [Mark]) -> [[Double]] {
                drawing.map { [Double($0.ink)!, Double($0.box.minX), Double($0.box.minY),
                               Double($0.box.width), Double($0.box.height)] }
            }
            return ["page": stored.id.uuidString, "revision": String(stored.revision),
                    "live": marks(canvas.drawing.strokes), "saved": marks(try Marks.read(stored.ink))]
        case "masks":
            guard let canvas, let id = request["page"] as? String, let page = UUID(uuidString: id),
                  currentProps["pageId"] == id, let directory = module.fixturePaperDirectory(page),
                  let data = try? Data(contentsOf: directory.appendingPathComponent("folio-pages/\(page.uuidString).folio-page")),
                  let stored = try? PropertyListDecoder().decode(StoredPage.self, from: data),
                  stored.id == page else { return ["ok": false] }
            let saved = try Marks.read(stored.ink)
            return ["matches": saved == canvas.drawing.strokes, "masked": saved.map { $0.notch != nil }]
        case "eraseLast":
            guard let canvas, canvas.isUserInteractionEnabled, canvas.drawingGestureRecognizer.isEnabled,
                  let eraser = canvas.tool as? PKEraserTool, !canvas.drawing.strokes.isEmpty,
                  let delegate = canvas.delegate else { return ["ok": false] }
            delegate.canvasViewDidBeginUsingTool(canvas)
            // Supply the drawing sample for the installed tool, never the requested UI label.
            if eraser.eraserType == .bitmap {
                let index = canvas.drawing.strokes.count - 1
                canvas.drawing.strokes[index].notch = CGRect(x: 1, y: 1, width: 2, height: 2)
            } else {
                canvas.drawing.strokes.removeLast()
            }
            delegate.canvasViewDrawingDidChange(canvas)
            delegate.canvasViewDidEndUsingTool(canvas)
        case "peek":
            guard let canvas, let gesture = canvas.gestureRecognizers?.first,
                  let surface = instance?.view as? InkSurface else { return ["ok": false] }
            let touch = UITouch()
            let event = UIEvent(allTouches: [touch])
            let start = touch.point
            gesture.touchesBegan([touch], with: event)
            var widths = [Int]()
            var states = [String]()
            func sample() {
                widths.append(Int(surface.peekOffset))
                states.append(surface.creationArmed.map { $0 ? "release" : "new" } ?? "off")
            }
            let steps = request["threshold"] as? Bool == true ? [-9,-10,-63,-64,-91,-92,-63,10] : [-4,-20,-100,80,-40]
            for dx in steps {
                touch.point.x = start.x + CGFloat(dx)
                gesture.touchesMoved([touch], with: event)
                sample()
            }
            switch request["interrupt"] as? String {
            case "pencil":
                let pencil = UITouch()
                pencil.type = .pencil
                gesture.touchesBegan([pencil], with: UIEvent(allTouches: [touch, pencil]))
            case "zoom":
                canvas.zoomScale = 2
                gesture.touchesMoved([touch], with: event)
                canvas.zoomScale = 1
            default:
                gesture.touchesCancelled([touch], with: event)
            }
            sample()
            touch.point.x = start.x - 120
            gesture.touchesEnded([touch], with: event)
            gesture.reset()
            await module.drainFixtureQueue()
            return ["widths": widths, "states": states]
        case "lift":
            guard let canvas, let delegate = canvas.delegate else { return ["ok": false] }
            let owner = module
            var busyUpdates = 0
            owner.context.observeChange = {
                MainActor.assumeIsolated {
                    if owner.fixtureSaving { busyUpdates += 1 }
                }
            }
            defer { owner.context.observeChange = nil }
            delegate.canvasViewDidBeginUsingTool(canvas)
            canvas.drawing.strokes.append(Mark("42", 30, 30))
            let mark = canvas.drawing
            delegate.canvasViewDrawingDidChange(canvas)
            delegate.canvasViewDidEndUsingTool(canvas)
            await module.drainFixtureQueue()
            return ["savingUpdates": busyUpdates, "sameCanvas": self.canvas === canvas,
                    "sameInk": canvas.drawing == mark]
        case "stroke":
            guard let canvas, canvas.isUserInteractionEnabled, canvas.drawingGestureRecognizer.isEnabled,
                  let delegate = canvas.delegate else {
                return ["ok": false]
            }
            delegate.canvasViewDidBeginUsingTool(canvas)
            let value = request["value"] as! Int
            canvas.drawing.strokes.append(Mark(String(value),
                CGFloat(request["x"] as? Double ?? 50), CGFloat(request["y"] as? Double ?? 50),
                CGFloat(request["width"] as? Double ?? 4)))
            delegate.canvasViewDrawingDidChange(canvas)
            delegate.canvasViewDidEndUsingTool(canvas)
            if request["immediate"] as? Bool == true { swipe(canvas, "left") }
        case "turnContact":
            // A drawing recognizer can observe contact before its tool delegate
            // begins. Isolate each boundary so a later check cannot hide a miss.
            guard let canvas, let turn = canvas.gestureRecognizers?.first, turn.isEnabled,
                  let phase = request["phase"] as? String,
                  ["begin", "move", "release", "queued", "idle"].contains(phase) else { return ["ok": false] }
            let drawing = canvas.drawingGestureRecognizer
            let tool = canvas.tool is PKEraserTool ? "eraser" : canvas.tool is PKInkingTool ? "pen" : "other"
            let touch = UITouch()
            // Keep both endpoints on the centered fitted sheet, including
            // an inserted PDF mounted at the smaller Pages tray height.
            touch.point = CGPoint(x: canvas.bounds.width / 2 + 50, y: canvas.bounds.height / 2)
            let event = UIEvent(allTouches: [touch])
            drawing.numberOfTouches = phase == "begin" ? 1 : 0
            turn.touchesBegan([touch], with: event)
            touch.point.x -= 50
            drawing.numberOfTouches = phase == "move" ? 1 : 0
            turn.touchesMoved([touch], with: event)
            touch.point.x -= 50
            drawing.numberOfTouches = phase == "release" ? 1 : 0
            turn.touchesEnded([touch], with: event)
            turn.reset()
            drawing.numberOfTouches = phase == "queued" ? 1 : 0
            await module.drainFixtureQueue()
            drawing.numberOfTouches = 0
            return ["ok": true, "tool": tool]
        case "gesture":
            guard let canvas else { return ["ok": false] }
            swipe(canvas, request["mode"] as! String)
        case "drawingPolicy":
            guard let canvas else { return ["ok": false] }
            canvas.drawingPolicy = .anyInput
            module.canvasChanged()
        case nil:
            return await withCheckedContinuation { reply in
                module.later(request, reply: ExactReply { reply.resume(returning: $0) })
            }
        default:
            fatalError("Unknown test input")
        }
        await module.drainFixtureQueue()
        return ["ok": true]
    }

    func swipe(_ canvas: PKCanvasView, _ mode: String) {
        let gesture = canvas.gestureRecognizers!.first!
        guard gesture.isEnabled else { return }
        let touch = UITouch()
        let event = UIEvent(allTouches: [touch])
        let size = canvas.contentSize, scale = canvas.zoomScale
        if mode == "pencil" { touch.type = .pencil }
        if mode == "zoomed" { canvas.zoomScale = 2 }
        if mode == "pan" { canvas.contentSize.width = 1600 }
        if mode == "tall" { canvas.contentSize.height = 1600 }
        // Model a settled canvas whose content extent rounded up to a device pixel.
        if mode == "roundedLeft" || mode == "roundedRight" { canvas.contentSize.height += 0.25 }
        if mode == "overflow" { canvas.contentSize.height += 0.75 }
        gesture.touchesBegan([touch], with: event)
        touch.point.x += (mode == "right" || mode == "roundedRight") ? 100 : mode == "short" ? -20 : -100
        if mode == "multi" {
            let extra = UITouch()
            gesture.touchesBegan([extra], with: UIEvent(allTouches: [touch, extra]))
        }
        if mode == "transient" {
            canvas.zoomScale = 2
            gesture.touchesMoved([touch], with: event)
            canvas.zoomScale = scale
        }
        if mode == "cancel" { gesture.touchesCancelled([touch], with: event) }
        gesture.touchesEnded([touch], with: event)
        if mode == "duplicate" { gesture.touchesEnded([touch], with: event) }
        gesture.reset()
        canvas.zoomScale = scale
        canvas.contentSize = size
    }
}

// Imported and filed notebooks have their own archive roots.
extension FolioInkModule {
    @MainActor fileprivate func fixturePaperDirectory(_ page: UUID) -> URL? {
        guard selected(page) != nil else { return nil }
        return notebook?.paperDirectory
    }
}

extension FolioInkModule {
    @MainActor fileprivate var fixtureSaving: Bool { savingPage != nil }
}
