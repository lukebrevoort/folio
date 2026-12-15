// Linux-only contact and raster doubles. All requests go through FolioInkModule.
import Foundation

extension Reopen {
    func controls(qualified: Bool) async throws {
        typealias Row = [String: Any]
        typealias Scope = [String: String]
        func scope(_ value: Row) -> Scope { value["scope"] as! Scope }
        func ticket(_ value: Row) -> String { value["ticket"] as! String }
        func visit(_ value: Row) -> String { value["canvasVisit"] as! String }
        func make(_ op: String, _ value: Row) -> Row {
            let source = scope(value)
            return ["op": op, "source": source, "book": source["book"]!, "page": source["page"]!,
                    "revision": "", "ticket": ticket(value)]
        }
        func reject(_ request: Row) async {
            let reply = await send(request)
            precondition(reply["ok"] as? Bool == false, "accepted obsolete control \(request["op"]!)")
        }
        func check(_ condition: Bool, _ reason: String) { precondition(condition, reason) }
        let initial = await request("state")
        let id = scope(initial)["page"]!
        precondition(ticket(initial).isEmpty && visit(initial).isEmpty)
        let view = try await mount(id)
        let start = await request("state")
        let first = canvas(view)
        if !qualified {
            precondition(ticket(start).isEmpty && start["canvasMounted"] as? Bool == true)
            finish(first, [11])
            try await saved(id, [11], "normal drawing while controls unavailable")
            let clean = await request("state")
            precondition(ticket(clean).isEmpty && clean["canUndo"] as? Bool == true)
            for op in ["useEraser", "usePen", "undo", "redo", "saveTool"] {
                var command = make(op, clean)
                command["ticket"] = UUID().uuidString
                command["tool"] = PenSettings.initial.reply
                command["erasing"] = false
                await reject(command)
            }
            try view.setProps(await props(id, "eraser"))
            precondition(first.tool is PKInkingTool && first.drawing.strokes == [11])
            print("PASS unqualified mounted host kept writing and refused all five forged control operations")
            return
        }
        precondition(UUID(uuidString: ticket(start)) != nil && UUID(uuidString: visit(start)) != nil)
        let old = make("useEraser", start)
        await reject(make("undo", start))
        await reject(make("redo", start))
        var missing = old
        missing.removeValue(forKey: "ticket")
        await reject(missing)
        first.delegate!.canvasViewDidBeginUsingTool(first)
        check(ticket(await request("state")).isEmpty, "live contact had a ticket")
        await reject(old)
        first.delegate!.canvasViewDidEndUsingTool(first)
        check(ticket(await request("state")).isEmpty, "settling had a ticket")
        try await saved(id, [], "no-change contact")
        let resumed = await request("state")
        precondition(scope(start) == scope(resumed) && ticket(start) != ticket(resumed))
        await reject(old)
        let racing = make("useEraser", resumed)
        let refused = await send(racing) {
            // The view leaves and returns while the command waits on the owner's queue.
            // Keep page, archive, canvas, visit and apparent eligibility unchanged.
            view.view.attached = false
            view.view.didMoveToWindow()
            view.view.attached = true
            view.view.didMoveToWindow()
        }
        precondition(refused["ok"] as? Bool == false && first.tool is PKInkingTool, "late ticket accepted at dequeue")
        let settled = await request("state")
        let original = make("useEraser", settled)
        var duplicate: Bool?
        let changed = await send(original) {
            module.later(original, reply: ExactReply { duplicate = $0["ok"] as? Bool })
        }
        precondition(changed["ok"] as? Bool == true && duplicate == false && first.tool is PKEraserTool)
        let eraser = await request("state")
        precondition(ticket(eraser) != ticket(settled) && visit(eraser) == visit(settled))
        await perform("usePen", id)
        await reject(original)
        let restored = await request("state")
        precondition(scope(settled) == scope(restored) && first.tool is PKInkingTool)
        let replacement = try await mount(id)
        let live = await request("state")
        precondition(scope(live) == scope(restored) && visit(live) != visit(restored)
                     && ticket(live) != ticket(restored))
        await reject(make("useEraser", restored))
        view.destroy()
        let latest = canvas(replacement)
        let contact = make("useEraser", live)
        // A changed drawing first observed during the command's capture also retires the ticket.
        latest.drawing.strokes = [11, 22]
        await reject(contact)
        try await saved(id, [11, 22], "last capture superseded the tool command")
        precondition(latest.tool is PKInkingTool)
        let drawn = await request("state")
        let undo = await send(make("undo", drawn))
        let committed = undo["saved"] as! Scope
        precondition(undo["ok"] as? Bool == true && committed["edit"] == undo["captured"] as? String
                     && committed["from"] == "1" && committed["revision"] == "2")
        let undone = await request("state")
        precondition(visit(undone) != visit(drawn) && ticket(undone) != ticket(drawn))
        precondition(canvas(replacement).drawing.strokes.isEmpty)
        await reject(make("undo", drawn))
        await perform("redo", id)
        try await saved(id, [11, 22], "fresh redo")
        let redone = await request("state")
        let beforeGrid = make("useEraser", redone)
        await perform("showPages", id)
        let grid = await request("state")
        precondition(ticket(grid).isEmpty && (grid["previews"] as! [Row]).count == 1)
        await perform("dismissPages", id)
        await reject(beforeGrid)
        let back = await request("state")
        precondition(scope(redone) == scope(back) && ticket(back) != ticket(redone))
        replacement.destroy()
        await reject(make("useEraser", back))
        print("PASS control tickets rotated on contact, settlement, eligibility ABA, remount, save, tool ABA, history, Pages and detach")
    }
}
