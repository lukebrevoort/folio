import Foundation

// The writer modes feed synthetic samples to the real writer through #99's
// inert Linux host. Preview mode keeps speculative bytes in a separate buffer.
@main @MainActor
private struct Check {
    typealias Gate = ProvisionalErase
    let module: FolioInkModule
    let view: ExactNativeInstance
    let id: String
    let file: URL
    let visit = UUID()
    var canvas: PKCanvasView { view.view.subviews.last as! PKCanvasView }
    let base: [UInt8] = [10, 20], future: [UInt8] = [10, 20, 30], partial: [UInt8] = [20]

    static func send(_ module: FolioInkModule, _ op: String, _ id: String = "") async -> [String: Any] {
        await withCheckedContinuation { c in
            module.later(["op": op, "page": id], reply: ExactReply { c.resume(returning: $0) })
        }
    }

    static func main() async throws {
        let args = CommandLine.arguments, root = URL(fileURLWithPath: args[1])
        let module = FolioInkModule(context: ExactContext(data: root))
        let state = await send(module, "state"), id = state["active"] as! String
        let view = try FolioInkModule.views["folio-ink"]!.make(module, ["pageId": id], ExactNativeEvents())
        let check = Self(module: module, view: view, id: id,
                         file: root.appendingPathComponent("folio-pages/\(id).folio-page"))
        if args[2] == "reopen" {
            let expected = try Data(contentsOf: root.appendingPathComponent("expected"))
            let actual = try Data(contentsOf: check.file)
            let page = try PropertyListDecoder().decode(StoredPage.self, from: actual)
            precondition(expected == actual && page.id.uuidString == id && page.ink == Data(check.canvas.drawing.strokes))
            precondition(["dirty", "canUndo", "canRedo"].allSatisfy { state[$0] as? Bool == false })
            if args.last == "replacement" {
                print("  cold reopen r\(page.revision) ink=\(Array(page.ink))")
            }
            return
        }
        try await check.exercise(args[2], args[3])
    }

    // Keep intermediate states for independent reopen after this writer exits.
    func witness(_ label: String? = nil) throws {
        let root = file.deletingLastPathComponent().deletingLastPathComponent()
        try Data(contentsOf: file).write(to: root.appendingPathComponent("expected"))
        if let label { try FileManager.default.copyItem(at: root, to: root.appendingPathExtension(label)) }
    }

    func drained(duringPreview: Bool = false) async throws -> (StoredPage, Bool) {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        for _ in 0..<2000 {
            let state = await Self.send(module, "state")
            if state["dirty"] as? Bool == false {
                let page = try PropertyListDecoder().decode(StoredPage.self, from: Data(contentsOf: file))
                precondition(page.id.uuidString == id)
                if !duringPreview { precondition(page.ink == Data(canvas.drawing.strokes)) }
                precondition(state["canUndo"] as? Bool == true)
                return (page, state["canRedo"] as! Bool)
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        fatalError("save did not drain")
    }

    func expect(_ marks: [UInt8], _ revision: UInt64, redo: Bool) async throws {
        let (page, actual) = try await drained()
        precondition(page.ink == Data(marks) && page.revision == revision && actual == redo)
    }

    func step(_ op: String, _ marks: [UInt8], _ revision: UInt64, redo: Bool) async throws {
        let reply = await Self.send(module, op, id)
        precondition(reply["ok"] as? Bool == true)
        try await expect(marks, revision, redo: redo)
    }

    func writePen(_ marks: [UInt8], _ revision: UInt64) async throws {
        let pen = canvas
        precondition(pen.tool is PKInkingTool && pen.isUserInteractionEnabled)
        pen.delegate!.canvasViewDidBeginUsingTool(pen)
        pen.drawing.strokes = marks
        pen.delegate!.canvasViewDidEndUsingTool(pen)
        try await expect(marks, revision, redo: false)
    }

    func exercise(_ mode: String, _ order: String) async throws {
        for (index, marks) in [[10], base, future].enumerated() {
            try await writePen(marks, UInt64(index + 1))
        }
        try await step("undo", base, 4, redo: true)
        let before = try Data(contentsOf: file)
        try view.setProps(["pageId": id, "inkTool": "eraser"])
        precondition(canvas.tool is PKEraserTool)
        if mode == "replacement" { return try await replacement(order, before: before) }
        if mode == "writer" || mode == "writer99" {
            try await writer(order)
        } else {
            precondition(mode == "preview")
            try await preview(order)
        }

        if order == "completed" || order == "lateFinal" {
            let result = order == "completed" ? partial : []
            try await expect(result, 5, redo: false)
            try witness("erase")
            try await step("undo", base, 6, redo: true)
            try witness("undo")
            try await step("redo", result, 7, redo: false)
            try witness()
            print("PASS \(mode) \(order) r5 \(result), Undo r6, Redo r7")
            return
        }

        let (page, redo) = try await drained()
        let unchanged = try Data(contentsOf: file) == before
        try witness("erase")
        let reply = await Self.send(module, "undo", id)
        precondition(reply["ok"] as? Bool == true)
        let (undo, hasRedo) = try await drained()
        try witness("undo")
        guard unchanged, page.revision == 4, page.ink == Data(base), redo,
              undo.revision == 5, undo.ink == Data([10]), hasRedo else {
            print("FAIL \(mode) \(order) expected r4 [10, 20] redo=true -> Undo r5 [10]")
            print("observed r\(page.revision) \(Array(page.ink)) redo=\(redo) -> Undo r\(undo.revision) \(Array(undo.ink))")
            exit(1)
        }
        try await step("redo", base, 6, redo: true)
        try await step("redo", future, 7, redo: false)
        if order == "cancelAfter" {
            try view.setProps(["pageId": id, "inkTool": "pen"])
            try await writePen(future + [40], 8)
            try await step("undo", future, 9, redo: true)
            try await step("redo", future + [40], 10, redo: false)
            print("PASS fresh Pen after cancellation, Undo r9, Redo r10")
        }
        try witness()
        print("PASS \(mode) \(order) unchanged r4, Undo [10], both Redos")
    }

    func replacement(_ order: String, before: Data) async throws {
        precondition(order == "clean" || order == "interrupted")
        let old = canvas
        if order == "interrupted" {
            old.delegate!.canvasViewDidBeginUsingTool(old)
            old.drawing.strokes = partial
            old.delegate!.canvasViewDrawingDidChange(old)
            // Replace before any End or restore. Teardown cannot confirm an edit.
        }
        let fresh = try FolioInkModule.views["folio-ink"]!.make(module, ["pageId": id], ExactNativeEvents())
        let next = Self(module: module, view: fresh, id: id, file: file)
        precondition(next.canvas !== old && next.canvas.isUserInteractionEnabled)
        let mounted = next.canvas.drawing.strokes
        let intactAtMount = try Data(contentsOf: file) == before
        view.destroy()
        // Drain only the writer's disk queue. Keep both observations even on disagreement.
        let (saved, redo) = try await next.drained(duringPreview: true)
        let displayed = next.canvas.drawing.strokes
        let unchanged = try Data(contentsOf: file) == before
        try next.witness()
        print("replacement \(order) mounted=\(mounted) diskIntact=\(intactAtMount)")
        print("  afterDestroy=\(displayed) saved=r\(saved.revision) \(Array(saved.ink)) redo=\(redo)")
        guard mounted == base, intactAtMount, displayed == base, unchanged, saved.ink == Data(base),
              saved.revision == 4, redo else {
            print("FAIL expected both canvas samples [10, 20], unchanged r4 bytes and Redo")
            exit(1)
        }
        print("PASS replacement \(order)")
    }

    func writer(_ order: String) async throws {
        let pen = canvas, delegate = pen.delegate!
        func sample(_ marks: [UInt8]) {
            pen.drawing.strokes = marks
            delegate.canvasViewDrawingDidChange(pen)
        }
        delegate.canvasViewDidBeginUsingTool(pen)
        sample(partial)
        if order == "before" { sample(base) }
        delegate.canvasViewDidEndUsingTool(pen)
        if order == "delayed" {
            let (record, _) = try await drained(duringPreview: true)
            print("  before late restore r\(record.revision) \(Array(record.ink))")
        }
        if order == "after" || order == "delayed" { sample(base) }
    }

    func preview(_ order: String) async throws {
        let source = Gate.Source.synthetic(), gate = Gate(source: source)
        func target(_ visit: UUID) throws -> Gate.Target {
            let page = try PropertyListDecoder().decode(StoredPage.self, from: Data(contentsOf: file))
            return Gate.Target(owner: ObjectIdentifier(view), canvas: ObjectIdentifier(canvas),
                               visit: visit, page: page.id, revision: page.revision, archive: page.ink)
        }
        let start = try target(visit)
        precondition(Gate().begin(on: start) == nil)
        let contact = gate.begin(on: start)!
        let pen = canvas, delegate = pen.delegate!
        delegate.canvasViewDidBeginUsingTool(pen)
        gate.observe(Data(partial), for: contact)
        if order == "before" { gate.observe(Data(base), for: contact) }
        if order != "cancel" && order != "early" { gate.end(contact) }
        precondition(gate.begin(on: start) == nil)
        let blocked = await Self.send(module, "undo", id)
        precondition(blocked["ok"] as? Bool == false)
        if order == "delayed" || order == "contradiction" {
            for _ in 0..<8 { try await expect(base, 4, redo: true) }
        }
        if ["after", "delayed", "contradiction"].contains(order) { gate.observe(Data(base), for: contact) }
        if order == "lateFinal" { gate.observe(Data(), for: contact) }
        var current = try target(visit)
        switch order {
        case "retire": gate.retire()
        case "owner": current.owner = ObjectIdentifier(module)
        case "canvas": current.canvas = ObjectIdentifier(view)
        case "visit": current.visit = UUID()
        case "page": current.page = UUID()
        case "revision": current.revision += 1
        case "archive": current.archive = Data(future)
        default: break
        }
        let terminal: Gate.Terminal
        switch order {
        case "cancel", "cancelAfter": terminal = .cancelled
        case "before", "after", "delayed": terminal = .completed(Data(base))
        case "lateFinal": terminal = .completed(Data())
        default: terminal = .completed(Data(partial))
        }
        precondition(gate.finish(contact, from: .synthetic(), on: current, with: terminal) == .ignored)
        let decision = gate.finish(contact, from: source, on: current, with: terminal)
        switch order {
        case "retire": precondition(decision == .ignored)
        case "completed": precondition(decision == .commit(Data(partial)))
        case "lateFinal": precondition(decision == .commit(Data()))
        default: precondition(decision == .discarded)
        }
        if case let .commit(bytes) = decision { pen.drawing = try PKDrawing(data: bytes) }
        delegate.canvasViewDidEndUsingTool(pen)
        let next = gate.begin(on: start)!
        gate.observe(Data(partial), for: contact)
        gate.end(contact)
        precondition(gate.finish(contact, from: source, on: start, with: .completed(Data(partial))) == .ignored)
        precondition(gate.begin(on: start) == nil)
        gate.retire()
        precondition(gate.finish(next, from: source, on: start, with: terminal) == .ignored)
    }
}
