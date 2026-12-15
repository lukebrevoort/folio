import Foundation

// Synthetic callback order only. Host.swift provides no cancellation signal.
@main @MainActor
private struct SettlementCheck {
    let module: FolioInkModule
    let view: ExactNativeInstance
    let id: String
    let file: URL
    var canvas: PKCanvasView { view.view.subviews.last as! PKCanvasView }

    static func send(_ module: FolioInkModule, _ op: String, _ id: String = "") async -> [String: Any] {
        await withCheckedContinuation { reply in
            module.later(["op": op, "page": id], reply: ExactReply { reply.resume(returning: $0) })
        }
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[1])
        let module = FolioInkModule(context: ExactContext(data: root))
        let state = await send(module, "state")
        let id = state["active"] as! String
        let view = try FolioInkModule.views["folio-ink"]!.make(module, ["pageId": id], ExactNativeEvents())
        let check = Self(module: module, view: view, id: id,
                         file: root.appendingPathComponent("folio-pages/\(id).folio-page"))
        let witness = root.appendingPathComponent("expected")
        if args[3] == "write" {
            try await check.exercise(args[2])
            try Data(contentsOf: check.file).write(to: witness)
        } else {
            let before = try Data(contentsOf: witness), after = try Data(contentsOf: check.file)
            let page = try PropertyListDecoder().decode(StoredPage.self, from: after)
            precondition(before == after && page.id.uuidString == id && page.ink == Data(check.canvas.drawing.strokes))
            precondition(state["dirty"] as? Bool == false && state["canUndo"] as? Bool == false &&
                         state["canRedo"] as? Bool == false)
            print("PASS \(args[2]) reopened exact record \(check.canvas.drawing.strokes) with fresh history")
        }
    }

    @discardableResult
    func settled(_ marks: [UInt8], _ revision: UInt64, redo: Bool, allowSkipped: Bool = false) async throws -> UInt64 {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        for _ in 0..<2000 {
            let state = await Self.send(module, "state")
            if state["dirty"] as? Bool == false {
                let page = try PropertyListDecoder().decode(StoredPage.self, from: Data(contentsOf: file))
                guard page.revision == revision || (allowSkipped && page.revision == revision + 1),
                      page.ink == Data(marks), canvas.drawing.strokes == marks,
                      state["canUndo"] as? Bool == true, state["canRedo"] as? Bool == redo else {
                    fatalError("wanted \(marks) r\(revision) redo=\(redo), got \(Array(page.ink)) r\(page.revision) redo=\(state["canRedo"]!)")
                }
                return page.revision
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        fatalError("save did not drain")
    }

    func step(_ op: String, _ marks: [UInt8], _ revision: UInt64, redo: Bool) async throws {
        let reply = await Self.send(module, op, id)
        precondition(reply["ok"] as? Bool == true)
        try await settled(marks, revision, redo: redo)
    }

    func blocked() {
        var refusal: Bool?
        module.later(["op": "undo", "page": id], reply: ExactReply { refusal = $0["ok"] as? Bool == false })
        precondition(refusal == true, "history admitted during contact or settlement")
    }

    func exercise(_ order: String) async throws {
        let base: [UInt8] = [10, 20], future: [UInt8] = [10, 20, 30], partial: [UInt8] = [20]
        for (index, marks) in [[10] as [UInt8], base, future].enumerated() {
            let pen = canvas
            pen.delegate!.canvasViewDidBeginUsingTool(pen)
            pen.drawing.strokes = marks
            pen.delegate!.canvasViewDidEndUsingTool(pen)
            try await settled(marks, UInt64(index + 1), redo: false)
        }
        try await step("undo", base, 4, redo: true)
        let before = try Data(contentsOf: file)
        try view.setProps(["pageId": id, "inkTool": "eraser"])
        let eraser = canvas, delegate = eraser.delegate!
        precondition(eraser.tool is PKEraserTool)
        delegate.canvasViewDidBeginUsingTool(eraser)
        eraser.drawing.strokes = partial
        delegate.canvasViewDrawingDidChange(eraser)
        blocked()
        func refresh() throws {
            try view.setProps(["pageId": UUID().uuidString])
            precondition(!eraser.isUserInteractionEnabled)
            try view.setProps(["pageId": id, "inkTool": "pen"])
            precondition(canvas === eraser && eraser.isUserInteractionEnabled)
        }
        if order == "refresh" {
            try refresh()
            precondition(eraser.tool is PKEraserTool)
        }
        if ["before", "silentBefore", "afterSettlement"].contains(order) {
            eraser.drawing.strokes = base
            if order == "before" { delegate.canvasViewDrawingDidChange(eraser) }
        }
        delegate.canvasViewDidEndUsingTool(eraser)
        blocked()
        switch order {
        case "before", "silentBefore", "silentAfter", "after", "burst", "refresh":
            if order == "refresh" {
                try refresh()
                precondition(eraser.tool is PKInkingTool)
            }
            if order == "burst" {
                for _ in 0..<64 {
                    eraser.drawing.strokes = []
                    delegate.canvasViewDrawingDidChange(eraser)
                    eraser.drawing.strokes = partial
                    delegate.canvasViewDrawingDidChange(eraser)
                }
            }
            eraser.drawing.strokes = base
            if order == "after" || order == "burst" { delegate.canvasViewDrawingDidChange(eraser) }
            try await settled(base, 4, redo: true)
            let after = try Data(contentsOf: file)
            precondition(before == after)
            try await step("undo", [10], 5, redo: true)
            try await step("redo", base, 6, redo: true)
            try await step("redo", future, 7, redo: false)
            try await step("undo", base, 8, redo: true)
            print("PASS \(order) preserved r4 bytes and both history branches")
        case "completed", "lateFinal", "silentFinal", "afterSettlement":
            let result: [UInt8] = order == "completed" || order == "afterSettlement" ? partial : []
            if order == "afterSettlement" { try await settled(base, 4, redo: true) }
            eraser.drawing.strokes = result
            if order == "lateFinal" || order == "afterSettlement" {
                delegate.canvasViewDrawingDidChange(eraser)
            }
            try await settled(result, 5, redo: false)
            try await step("undo", base, 6, redo: true)
            try await step("redo", result, 7, redo: false)
            print("PASS \(order) saved \(result) exactly once at r5, one Undo restored both marks")
        case "consecutive":
            // No queue turn between gestures. Saves may coalesce, Undo steps may not.
            delegate.canvasViewDidBeginUsingTool(eraser)
            eraser.drawing.strokes = []
            delegate.canvasViewDidEndUsingTool(eraser)
            let r = try await settled([], 5, redo: false, allowSkipped: true)
            try await step("undo", partial, r + 1, redo: true)
            try await step("undo", base, r + 2, redo: true)
            try await step("redo", partial, r + 3, redo: true)
            try await step("redo", [], r + 4, redo: false)
            print("PASS consecutive erases remained two separate Undo steps")
        case "takeover":
            eraser.drawing.strokes = []
            let next = try FolioInkModule.views["folio-ink"]!.make(module, ["pageId": id], ExactNativeEvents())
            let owner = Self(module: module, view: next, id: id, file: file)
            eraser.drawing.strokes = [88]
            delegate.canvasViewDrawingDidChange(eraser)
            delegate.canvasViewDidEndUsingTool(eraser)
            view.destroy()
            try await owner.settled([], 5, redo: false)
            try await owner.step("undo", base, 6, redo: true)
            try await owner.step("redo", [], 7, redo: false)
            print("PASS takeover flushed the final drawing once and rejected retired callbacks")
        default: fatalError("unknown order")
        }
    }
}
