import Foundation

@main @MainActor
struct Reopen {
    let root: URL
    let module: FolioInkModule

    // Historical migration regressions require a real pre-existing default book.
    // The production empty-start path never creates this index.
    static func makeLegacyFixture(_ root: URL) async throws {
        let legacy = try InkNotebook(directory: root)
        try await legacy.resume(blank: Data())
    }

    static func main() async throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[2], isDirectory: true)
        if ["write", "controls", "unqualified"].contains(args[1]) { try await makeLegacyFixture(root) }
        let run = Reopen(root: root, module: FolioInkModule(context: ExactContext(data: root, syntheticContacts: !["unqualified", "turn-unqualified"].contains(args[1]))))
        if args[1].hasPrefix("create-") { try await run.creation(String(args[1].dropFirst(7))) }
        else if args[1].hasPrefix("first-") { try await run.firstPage(String(args[1].dropFirst(6))) }
        else if args[1].hasPrefix("catalog-") { try await run.catalog(String(args[1].dropFirst(8))) }
        else if args[1].hasPrefix("turn-") { try await run.turn(String(args[1].dropFirst(5))) }
        else if ["unqualified", "controls"].contains(args[1]) { try await run.controls(qualified: args[1] == "controls") }
        else { try await run.check(args[1]) }
    }

    func send(_ request: [String: Any], afterSend: () -> Void = {}) async -> [String: Any] {
        await withCheckedContinuation { reply in
            module.later(request, reply: ExactReply { reply.resume(returning: $0) })
            afterSend()
        }
    }

    func request(_ op: String, _ id: String = "", afterSend: () -> Void = {}) async -> [String: Any] {
        if op == "state" { return await send(["op": op]) }
        var state = await request("state")
        var scope = state["scope"] as! [String: String]
        if (op == "openPage" || op == "newPage"), scope["grid"] == "" {
            let shown = await request("showPages", scope["page"]!)
            if shown["ok"] as? Bool != true { return shown }
            state = await request("state")
            scope = state["scope"] as! [String: String]
        }
        let page = (state["pages"] as! [[String: String]]).first { $0["id"] == id }
        var command: [String: Any] = ["op": op, "book": scope["book"]!, "page": id,
                                      "revision": op == "openPage" ? page?["revision"] ?? "" : "", "source": scope]
        if ["usePen", "useEraser", "undo", "redo"].contains(op) {
            command["ticket"] = state["ticket"]
        }
        return await send(command, afterSend: afterSend)
    }

    func props(_ id: String, _ tool: String = "pen") async -> [String: String] {
        let scope = await request("state")["scope"] as! [String: String]
        return ["notebookId": scope["book"]!, "visitId": scope["visit"]!, "pageId": id, "inkTool": tool]
    }

    func perform(_ op: String, _ id: String) async {
        let result = await request(op, id)
        precondition(result["ok"] as? Bool == true, "\(op) refused: \(result)")
    }

    func mount(_ id: String, tool: String = "pen") async throws -> ExactNativeInstance {
        try FolioInkModule.views["folio-ink"]!.make(module, await props(id, tool), ExactNativeEvents())
    }

    func canvas(_ view: ExactNativeInstance) -> PKCanvasView {
        view.view.subviews.last as! PKCanvasView
    }

    func finish(_ canvas: PKCanvasView, _ strokes: [UInt8]) {
        precondition(canvas.isUserInteractionEnabled && canvas.delegate != nil)
        canvas.delegate?.canvasViewDidBeginUsingTool(canvas)
        canvas.drawing.strokes = strokes
        canvas.delegate?.canvasViewDrawingDidChange(canvas)
        canvas.delegate?.canvasViewDidEndUsingTool(canvas)
    }

    func bytes(_ id: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("folio-pages/\(id).folio-page"))
    }

    func saved(_ id: String, _ strokes: [UInt8], _ context: String) async throws {
        // Drain the main-queue settlement and wait for Folio's own pending edit.
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        for _ in 0..<2000 {
            let state = await request("state")
            precondition(state["active"] as? String == id, "wrong active page")
            if state["dirty"] as? Bool == false && state["failed"] as? Bool == false {
                let page = try PropertyListDecoder().decode(StoredPage.self, from: bytes(id))
                guard page.id.uuidString == id, page.ink == Data(strokes) else { fatalError(context) }
                return
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        fatalError("save did not settle: \(context)")
    }

    func check(_ phase: String) async throws {
        let state = await request("state")
        let a = state["active"] as! String
        let initial = try await mount(a)
        let witness = root.appendingPathComponent("neighbor")
        let identity = root.appendingPathComponent("source")
        precondition(state["canUndo"] as? Bool == false && state["canRedo"] as? Bool == false)
        if phase == "write" {
            finish(canvas(initial), [11, 22])
            try await saved(a, [11, 22], "initial drawing")
            await perform("newPage", a)
            let b = await request("state")["active"] as! String
            precondition(b != a)
            try initial.setProps(await props(b))
            finish(canvas(initial), [99])
            try await saved(b, [99], "neighbor drawing")
            try bytes(b).write(to: witness)
            await perform("openPage", a)
            try initial.setProps(await props(a))
            try Data(a.utf8).write(to: identity)
            print("PASS write two pages and reselect the first")
            return
        }

        let pages = state["pages"] as! [[String: String]]
        let original = try Data(contentsOf: identity)
        precondition(pages.count == 2 && pages[0]["id"] == a && Data(a.utf8) == original)
        let b = pages[1]["id"]!
        let untouched = try Data(contentsOf: witness)
        let before = try bytes(b)
        precondition(before == untouched, "neighbor changed before reopen")
        if phase == "edit" {
            let pen = canvas(initial)
            precondition(pen.drawing.strokes == [11, 22] && pen.tool is PKInkingTool)
            try initial.setProps(await props(a, "eraser"))
            precondition(pen.tool is PKInkingTool, "props bypassed the ticket")
            await perform("useEraser", a)
            try initial.setProps(await props(a, "pen"))
            precondition(canvas(initial) === pen && pen.tool is PKEraserTool)
            // A refused mount partway through a single gesture must not add
            // the intermediate drawing to the undo stack.
            pen.delegate!.canvasViewDidBeginUsingTool(pen)
            pen.drawing.strokes = [11]
            pen.delegate!.canvasViewDrawingDidChange(pen)
            let busy = await request("openPage", b)
            precondition(busy["ok"] as? Bool == false, "live stroke allowed navigation")
            do {
                _ = try await mount(a, tool: "invalid")
                fatalError("invalid mount accepted")
            } catch is ExactNativeRefusal {}
            precondition(pen.isUserInteractionEnabled && pen.delegate != nil)
            pen.drawing.strokes = []
            pen.delegate!.canvasViewDrawingDidChange(pen)
            pen.delegate!.canvasViewDidEndUsingTool(pen)
            try await saved(a, [], "full erase")
            await perform("undo", a)
            guard canvas(initial).drawing.strokes == [11, 22] else {
                fatalError("refused mount split one erase into partial undo")
            }
            try await saved(a, [11, 22], "whole undo after refused mount")
            finish(canvas(initial), [11])
            try await saved(a, [11], "eraser result")
            await perform("undo", a)
            precondition(canvas(initial).drawing.strokes == [11, 22])
            try await saved(a, [11, 22], "undo archive")
            await perform("redo", a)
            precondition(canvas(initial).drawing.strokes == [11])
            try await saved(a, [11], "redo archive")
            print("PASS cold reopen, vector tool selection, synthetic erase, undo and redo")

            // A retained view can settle or detach after another view took over.
            let retired = canvas(initial)
            let delayed = retired.delegate!
            let replacement = try await mount(a)
            finish(canvas(replacement), [11, 33])
            try await saved(a, [11, 33], "replacement edit")
            retired.drawing.strokes = [88]
            delayed.canvasViewDrawingDidChange(retired)
            try initial.setProps(await props(a))
            let disabled = !retired.isUserInteractionEnabled && retired.delegate == nil
            initial.destroy()
            try await saved(a, [11, 33], "retired surface overwrote replacement ink")

            precondition(disabled, "retired surface regained input")

            // Fail the final capture on disk. A queued transition is a barrier
            // behind the failed save, so a merely queued write cannot pass.
            let prior = try bytes(a)
            let folder = root.appendingPathComponent("folio-pages").path
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
            canvas(replacement).drawing.strokes = [11, 33, 44]
            let current = try await mount(a)
            guard canvas(current).drawing.strokes == [11, 33, 44] else { fatalError("missed last drawing on takeover") }
            replacement.destroy()
            let refused = await request("openPage", b)
            let failed = await request("state")
            let disk = try bytes(a)
            precondition(refused["ok"] as? Bool == false && failed["failed"] as? Bool == true &&
                         failed["dirty"] as? Bool == true && failed["active"] as? String == a &&
                         disk == prior && canvas(current).drawing.strokes == [11, 33, 44])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
            await perform("retry", a)
            try await saved(a, [11, 33, 44], "last drawing before takeover")
            print("PASS failed takeover save retained the drawing and blocked departure until retry")

            // Ignore a delayed tool start while input is locked, but keep a
            // final drawing delivered before the selection actually changes.
            let old = canvas(current)
            let late = old.delegate!
            let interrupted = await request("openPage", b) {
                precondition(!old.isUserInteractionEnabled)
                late.canvasViewDidBeginUsingTool(old)
                old.drawing.strokes.append(55)
                late.canvasViewDrawingDidChange(old)
            }
            guard interrupted["ok"] as? Bool == false else { fatalError("lost the departing page's last stroke") }
            try await saved(a, [11, 33, 44, 55], "save before navigation")
            // A refused choice keeps Pages open. The drawing is still owned by A.
            precondition(!old.isUserInteractionEnabled)
            await perform("dismissPages", a)
            precondition(old.isUserInteractionEnabled)

            // After selection changes the old delegate can no longer submit ink.
            await perform("openPage", b)
            old.drawing.strokes = [77]
            late.canvasViewDrawingDidChange(old)
            // A second selection is blocked until the actual B viewport is mounted.
            try await saved(b, [99], "late callback changed neighbor")
            late.canvasViewDidBeginUsingTool(old)
            let early = await request("openPage", a)
            precondition(early["ok"] as? Bool == false)
            try current.setProps(await props(b))
            let returned = await request("openPage", a)
            guard returned["ok"] as? Bool == true else { fatalError("stale begin blocked return to A") }
            try current.setProps(await props(a))
            guard canvas(current).drawing.strokes == [11, 33, 44, 55] else { fatalError("inactive page accepted late ink") }
            precondition(canvas(current).isUserInteractionEnabled && canvas(current) !== old)
            print("PASS replacement, final capture and inactive-page refusal")
        } else {
            precondition(phase == "verify" && canvas(initial).drawing.strokes == [11, 33, 44, 55])
            try await saved(a, [11, 33, 44, 55], "second cold reopen")
            print("PASS second cold reopen on the same page")
        }
        let after = try bytes(b)
        precondition(after == untouched, "neighbor file changed")
        print("PASS byte-identical neighbor")
    }
}
