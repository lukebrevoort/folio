@main @MainActor private struct Probe {
    private let module = FolioInkModule(context: ExactModuleContext(
        URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)))
    private var instance: ExactNativeInstance?
    private var currentProps = [String: String]()
    private var canvas: PKCanvasView? { instance?.view.subviews.last as? PKCanvasView }
    // Retain the real instance and its original delegate independently of
    // the web host to simulate events already enqueued at retirement.
    private var held: (view: ExactNativeInstance, canvas: PKCanvasView, delegate: any PKCanvasViewDelegate)?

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
        case "inspect":
            return ["drawing": canvas.map { $0.drawing.strokes.map { Int($0.ink)! } } ?? [],
                    "input": canvas?.isUserInteractionEnabled == true]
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
        case "stroke":
            guard let canvas, canvas.isUserInteractionEnabled, let delegate = canvas.delegate else {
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
        let touch = UITouch()
        let event = UIEvent(allTouches: [touch])
        if mode == "pencil" { touch.type = .pencil }
        if mode == "zoomed" { canvas.zoomScale = 2 }
        if mode == "pan" { canvas.contentSize.width = 1600 }
        if mode == "tall" { canvas.contentSize.height = 1600 }
        gesture.touchesBegan([touch], with: event)
        touch.point.x += mode == "right" ? 100 : mode == "short" ? -20 : -100
        if mode == "multi" {
            let extra = UITouch()
            gesture.touchesBegan([extra], with: UIEvent(allTouches: [touch, extra]))
        }
        if mode == "transient" {
            canvas.zoomScale = 2
            gesture.touchesMoved([touch], with: event)
            canvas.zoomScale = 1
        }
        if mode == "cancel" { gesture.touchesCancelled([touch], with: event) }
        gesture.touchesEnded([touch], with: event)
        if mode == "duplicate" { gesture.touchesEnded([touch], with: event) }
        gesture.reset()
        canvas.zoomScale = 1
        canvas.contentSize = .zero
    }
}
