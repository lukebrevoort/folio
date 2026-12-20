import Foundation

// The inert Linux host supplies one byte per synthetic stroke. All edits, history,
// saves and new-process reopens go through the standalone writer and its store.
@main @MainActor
private struct Check {
    let root: URL
    let module: FolioInkModule
    let order: String
    let original: [UInt8] = [10, 20], future: [UInt8] = [10, 20, 30]

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let module = FolioInkModule(context: ExactContext(data: root))
        try await Self(root: root, module: module, order: CommandLine.arguments[2]).run()
    }

    func send(_ op: String, _ id: String = "") async -> [String: Any] {
        await withCheckedContinuation { reply in
            module.later(["op": op, "page": id], reply: ExactReply { reply.resume(returning: $0) })
        }
    }

    func action(_ op: String, _ id: String, accepted: Bool = true) async {
        let reply = await send(op, id)
        precondition(reply["ok"] as? Bool == accepted, "\(order) unexpected \(op) result")
    }

    func mount(_ id: String, tool: String = "pen") throws -> ExactNativeInstance {
        try FolioInkModule.views["folio-ink"]!.make(module, ["pageId": id, "inkTool": tool], ExactNativeEvents())
    }

    func canvas(_ view: ExactNativeInstance) -> PKCanvasView { view.view.subviews.last as! PKCanvasView }

    func bytes(_ id: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("folio-pages/\(id).folio-page"))
    }

    func expect(_ id: String, _ view: ExactNativeInstance, _ marks: [UInt8], _ revision: UInt64,
                redo: Bool, undo: Bool = true) async throws {
        // Drain already enqueued captures and writes. This is not a contact completion signal.
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        await action("barrier", id, accepted: false) // Unknown op, serialized without side effects.
        let state = await send("state")
        let page = try PropertyListDecoder().decode(StoredPage.self, from: bytes(id))
        let live = canvas(view)
        guard state["active"] as? String == id, state["dirty"] as? Bool == false,
              state["canRedo"] as? Bool == redo, state["canUndo"] as? Bool == undo,
              live.isUserInteractionEnabled, live.drawing.strokes == marks, page.id.uuidString == id,
              page.ink == Data(marks), page.revision == revision else {
            print("FAIL \(order) expected r\(revision) \(marks) redo=\(redo), canvas=\(live.drawing.strokes)",
                  "disk=r\(page.revision) \(Array(page.ink)) redo=\(state["canRedo"] as! Bool)")
            exit(1)
        }
    }

    func write(_ view: ExactNativeInstance, _ marks: [UInt8]) {
        let pen = canvas(view)
        precondition(pen.tool is PKInkingTool && pen.isUserInteractionEnabled)
        pen.delegate!.canvasViewDidBeginUsingTool(pen)
        pen.drawing.strokes = marks
        pen.delegate!.canvasViewDidEndUsingTool(pen)
    }

    func run() async throws {
        let state = await send("state")
        let neighbor = (state["pages"] as! [[String: String]])[0]["id"]!
        let witness = root.appendingPathComponent("neighbor")
        let expected = root.appendingPathComponent("expected")
        if order == "reopen" {
            let id = state["active"] as! String
            let record = try Data(contentsOf: expected)
            let page = try PropertyListDecoder().decode(StoredPage.self, from: record)
            let view = try mount(id)
            try await expect(id, view, Array(page.ink), page.revision, redo: false, undo: false)
            let exact = try id != neighbor && bytes(id) == record && bytes(neighbor) == Data(contentsOf: witness)
            precondition(exact)
            print("  cold reopen r\(page.revision) \(Array(page.ink)), neighbor identical")
            return
        }

        let first = try mount(neighbor)
        write(first, [91, 92])
        try await expect(neighbor, first, [91, 92], 1, redo: false)
        try bytes(neighbor).write(to: witness)
        await action("newPage", neighbor)
        let id = await send("state")["active"] as! String
        precondition(id != neighbor)
        try first.setProps(["pageId": id])
        for (i, marks) in [[10], original, future].enumerated() {
            write(first, marks)
            try await expect(id, first, marks, UInt64(i + 1), redo: false)
        }
        await action("undo", id)
        try await expect(id, first, original, 4, redo: true)
        let baseline = try bytes(id)
        let old = canvas(first), callback = old.delegate!
        func partialErase() {
            callback.canvasViewDidBeginUsingTool(old)
            old.drawing.strokes = [20]
            callback.canvasViewDrawingDidChange(old)
        }
        var current = first
        let postLift = ["after", "silent", "drained", "restoreRetry", "corrected", "freshPen",
                        "handoff", "liftDetach", "liftReplace", "nextErase"].contains(order)
        let penDeparture = ["pen", "penSwitch", "penPage"].contains(order)
        if penDeparture {
            callback.canvasViewDidBeginUsingTool(old)
            if order != "pen" {
                try first.setProps(["pageId": id, "inkTool": "eraser"])
                precondition(old.tool is PKInkingTool)
                callback.canvasViewDidEndUsingTool(old)
                precondition(old.tool is PKEraserTool)
                // No erase began. The final Pen drawing precedes its change callback.
            }
            if order == "penPage" {
                await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
                let reply: [String: Any] = await withCheckedContinuation { c in
                    module.later(["op": "openPage", "page": neighbor],
                                 reply: ExactReply { c.resume(returning: $0) })
                    precondition(!old.isUserInteractionEnabled)
                    old.drawing.strokes = [10, 20, 40]
                }
                precondition(reply["ok"] as? Bool == true)
                await action("openPage", id)
            } else {
                old.drawing.strokes = [10, 20, 40]
                first.destroy() // Preserve the existing final Pen capture on departure.
            }
        } else {
            try first.setProps(["pageId": id, "inkTool": "eraser"])
            precondition(old.tool is PKEraserTool && old === canvas(first))
            if order == "completed" {
                // A normal input lock without a stale callback keeps the same canvas.
                await action("openPage", UUID().uuidString, accepted: false)
                precondition(canvas(first) === old && old.isUserInteractionEnabled)
            }
            if ["completed", "restored", "detach", "props", "interrupted", "delayed"].contains(order) {
                partialErase()
                await action("undo", id, accepted: false)
            }
            switch order {
            case _ where postLift:
                partialErase()
                callback.canvasViewDidEndUsingTool(old)
                if order == "liftDetach" {
                    first.destroy()
                    break
                }
                if order == "liftReplace" {
                    current = try mount(id)
                    first.destroy()
                    break
                }
                if !["after", "silent"].contains(order) {
                    try await expect(id, first, [20], 5, redo: false)
                }
                if order == "corrected" {
                    old.drawing.strokes = []
                    callback.canvasViewDrawingDidChange(old)
                    try await expect(id, first, [], 6, redo: false)
                }
                if order == "nextErase" {
                    callback.canvasViewDidBeginUsingTool(old)
                    old.drawing.strokes = []
                    callback.canvasViewDidEndUsingTool(old)
                    try await expect(id, first, [], 6, redo: false)
                    await action("undo", id)
                    try await expect(id, first, [20], 7, redo: true)
                    await action("undo", id)
                    try await expect(id, first, original, 8, redo: true)
                    break
                }
                old.drawing.strokes = original
                if order == "handoff" {
                    current = try mount(id)
                    first.destroy()
                    old.drawing.strokes = [88]
                    callback.canvasViewDrawingDidChange(old)
                } else if order == "restoreRetry" {
                    let pages = root.appendingPathComponent("folio-pages")
                    let held = root.appendingPathComponent("held")
                    try FileManager.default.moveItem(at: pages, to: held)
                    try Data().write(to: pages)
                    callback.canvasViewDrawingDidChange(old)
                    await action("barrier", id, accepted: false)
                    let failed = await send("state")
                    precondition(failed["failed"] as? Bool == true && failed["canRedo"] as? Bool == true)
                    await action("openPage", neighbor, accepted: false)
                    try FileManager.default.removeItem(at: pages)
                    try FileManager.default.moveItem(at: held, to: pages)
                    await action("retry", id)
                } else if order != "silent" {
                    callback.canvasViewDrawingDidChange(old)
                }
                if order == "freshPen" {
                    try await expect(id, first, original, 4, redo: true)
                    try first.setProps(["pageId": id, "inkTool": "pen"])
                    write(first, [10, 20, 40])
                }
            case "completed", "restored":
                do {
                    _ = try mount(id, tool: "invalid")
                    fatalError("invalid replacement accepted")
                } catch is ExactNativeRefusal {}
                precondition(old.isUserInteractionEnabled && old.delegate != nil)
                if order == "restored" {
                    old.drawing.strokes = original
                    callback.canvasViewDrawingDidChange(old)
                }
                callback.canvasViewDidEndUsingTool(old)
            case "detach": first.destroy()
            case "props", "disabledBegin":
                try first.setProps(["pageId": neighbor])
                if order == "disabledBegin" {
                    precondition(!old.isUserInteractionEnabled)
                    partialErase()
                }
                callback.canvasViewDidEndUsingTool(old)
                try first.setProps(["pageId": id])
            case "locked":
                let reply: [String: Any] = await withCheckedContinuation { c in
                    module.later(["op": "openPage", "page": UUID().uuidString],
                                 reply: ExactReply { c.resume(returning: $0) })
                    precondition(!old.isUserInteractionEnabled)
                    partialErase()
                    callback.canvasViewDidEndUsingTool(old)
                }
                precondition(reply["ok"] as? Bool == false)
            case "departed", "returned":
                // No intervening props. The prior Eraser cannot own the page
                // after navigation, even when the active UUID matches again.
                await action("openPage", neighbor)
                precondition(!old.isUserInteractionEnabled)
                if order == "returned" { await action("openPage", id) }
                partialErase()
                callback.canvasViewDidEndUsingTool(old)
                await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
                if order == "departed" {
                    await action("openPage", id)
                    try first.setProps(["pageId": id])
                }
            case "clean", "interrupted", "delayed", "lateBegin":
                // The next requested tool can differ from the installed Eraser.
                if order == "delayed" { try first.setProps(["pageId": id, "inkTool": "pen"]) }
                current = try mount(id)
                precondition(canvas(current) !== old && canvas(current).drawing.strokes == original)
                if order == "lateBegin" {
                    partialErase()
                    callback.canvasViewDidEndUsingTool(old)
                }
                if order == "delayed" {
                    await action("redo", id)
                    try await expect(id, current, future, 5, redo: false)
                    callback.canvasViewDidEndUsingTool(old)
                    try first.setProps(["pageId": id, "inkTool": "pen"])
                    old.drawing.strokes = [88]
                    callback.canvasViewDrawingDidChange(old)
                }
                first.destroy()
            default: fatalError("unknown order")
            }
        }
        if ["detach", "pen", "penSwitch", "liftDetach"].contains(order) {
            // Drain any final write before creating the next owner.
            await action("barrier", id, accepted: false)
            current = try mount(id)
        }
        let didErase = ["completed", "liftDetach", "liftReplace"].contains(order)
        if order == "nextErase" {
            await action("redo", id)
            try await expect(id, current, [20], 9, redo: true)
        } else if didErase || penDeparture || order == "freshPen" || order == "delayed" {
            let result: [UInt8] = didErase ? [20] : (order == "delayed" ? future : [10, 20, 40])
            try await expect(id, current, result, 5, redo: false)
            await action("undo", id)
            try await expect(id, current, original, 6, redo: true)
            await action("redo", id)
            try await expect(id, current, result, 7, redo: false)
        } else {
            try await expect(id, current, original, 4, redo: true)
            let unchanged = try bytes(id) == baseline
            precondition(unchanged)
            if ["departed", "returned", "locked"].contains(order) {
                precondition(canvas(current) !== old && canvas(current).delegate != nil)
            }
            await action("retry", id, accepted: false)
            if postLift {
                await action("undo", id)
                try await expect(id, current, [10], 5, redo: true)
                await action("redo", id)
                try await expect(id, current, original, 6, redo: true)
                await action("redo", id)
                try await expect(id, current, future, 7, redo: false)
            } else {
                await action("redo", id)
                try await expect(id, current, future, 5, redo: false)
                await action("undo", id)
                try await expect(id, current, original, 6, redo: true)
            }
        }
        if ["delayed", "interrupted", "detach", "lateBegin"].contains(order) {
            precondition(!old.isUserInteractionEnabled && old.delegate == nil)
            precondition(!first.view.subviews.contains { ($0 as? PKCanvasView)?.delegate != nil })
        }
        let untouched = try bytes(neighbor) == Data(contentsOf: witness)
        precondition(untouched)
        try bytes(id).write(to: expected)
        print("PASS \(order) history and disk")
    }
}
