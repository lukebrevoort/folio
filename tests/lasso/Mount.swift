import Foundation

private struct Mismatch: Error { let message: String }
private func require(_ ok: Bool, _ message: String) throws {
    if !ok { throw Mismatch(message: message) }
}

@MainActor
final class Mounted {
    static let original = [Mark("blue", 18, 24), Mark("cross", 14, 30, 100),
                           Mark("red", 30, 34), Mark("outside", 140, 85)]
    static let moved = [Mark("blue", 38, 34), original[1], Mark("red", 50, 44), original[3]]
    static let pasted = moved + [Mark("blue", 48, 44), Mark("red", 60, 54)]
    static let witness = [Mark("witness", 80, 110)]
    static let loop = "20,20 70,20 70,65 20,65 20,20"
    static let drag = "30,32 70,52"
    let module: FolioInkModule
    let root: URL
    var instance: ExactNativeInstance!
    var canvas: PKCanvasView { instance.view.subviews.compactMap { $0 as? PKCanvasView }.only }
    var bookID = "", visit = ""
    var page = ""
    var other = ""
    var originalNeighbor = Data()

    init(_ root: URL) {
        self.root = root
        module = FolioInkModule(context: ExactModuleContext(root))
    }

    func file(_ id: String) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("folio-pages/\(id).folio-page"))
    }

    func call(_ message: Message) async -> Message {
        await withCheckedContinuation { continuation in
            module.later(message, reply: ExactReply { continuation.resume(returning: $0) })
        }
    }

    func state() async -> Message { await call(["op": "state"]) }
    func selection() async -> Message { await state()["selection"] as! Message }
    func ticket() async -> String { await selection()["ticket"] as! String }

    // The live entry passes through unmodified in serve(). Only the standalone
    // writer probes below construct requests directly.
    func scoped(_ message: Message) async -> Message {
        let snapshot = await state()
        var packet = message.merging(["book": bookID, "visit": visit, "source": snapshot["active"]!,
                                      "revision": snapshot["revision"]!, "folder": ""]) { old, _ in old }
        if let op = message["op"] as? String, op == "undo" || op == "redo" {
            packet["ticket"] = snapshot[op + "Ticket"]
        }
        return packet
    }

    func start(seed: Bool) async throws {
        if seed {
            let book = try InkNotebook(directory: root)
            try await book.resume(blank: Marks.write(Self.original))
            let first = book.active!
            try await book.create(blank: Marks.write(Self.witness))
            try book.select(first)
        }
        let receipt = root.appendingPathComponent("witness.bin")
        if !seed {
            try require(FileManager.default.fileExists(atPath: receipt.path), "missing reopen witness")
        }
        let initial = await state()
        bookID = initial["book"] as! String
        visit = initial["visit"] as! String
        guard let pages = initial["pages"] as? [[String: String]], pages.count == 2 else {
            throw Mismatch(message: "expected both fixture pages")
        }
        page = pages[0]["id"]!
        other = pages[1]["id"]!
        try require(initial["active"] as? String == page, "wrong active page")
        try require(initial["canvasMounted"] as? Bool == false, "premature mounted claim")
        try require(initial["undoTicket"] as? String == "" && initial["redoTicket"] as? String == "",
                    "unmounted writer published history tickets")
        originalNeighbor = try file(other)
        if seed { try originalNeighbor.write(to: receipt) }
        try require(try Data(contentsOf: receipt) == originalNeighbor, "neighbor changed on reopen")
        try mount("pen")
        try require(canvas.isUserInteractionEnabled && canvas.tool is PKInkingTool, "missing initial Pen")
        try require((initial["selection"] as? Message)?["ticket"] as? String == "",
                    "unmounted writer must expose an unavailable selection")
        try require(await ticket().isEmpty, "Pen issued a lasso ticket")
    }

    func mount(_ tool: String) throws {
        let old = instance
        instance = try FolioInkModule.views["folio-ink"]!.make(module, ["pageId": page, "bookId": bookID, "visitId": visit, "inkTool": tool])
        old?.destroy()
        instance.view.bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        instance.view.window = true
        canvas.bounds = instance.view.bounds
        canvas.window = true
        instance.view.didMoveToWindow()
        instance.view.layoutSubviews()
    }

    func set(_ tool: String, page id: String? = nil) throws {
        try instance.setProps(["pageId": id ?? page, "bookId": bookID, "visitId": visit, "inkTool": tool])
    }

    func preview(_ ticket: String, _ path: String? = nil) throws {
        try instance.setProps(["pageId": page, "bookId": bookID, "visitId": visit, "inkTool": "lasso",
                               "lassoDrag": "\(ticket)/\(path ?? Self.drag)"])
    }

    func restored() throws {
        try require(canvas.alpha == 1 && instance.view.subviews.count == 1, "hidden canvas or leftover preview")
    }

    func layers() throws -> (UIImageView, UIImageView) {
        guard canvas.alpha == 0, instance.view.subviews.count == 2, instance.view.subviews.last === canvas,
              let paper = instance.view.subviews.first as? UIImageView, paper.clipsToBounds,
              !paper.isUserInteractionEnabled,
              paper.subviews.count == 1, let ink = paper.subviews.first as? UIImageView else {
            throw Mismatch(message: "expected fixed and lifted ink in place of the original")
        }
        return (paper, ink)
    }

    func verify(_ marks: [Mark], revision: UInt64) throws {
        let bytes = try file(page)
        let record = try PropertyListDecoder().decode(StoredPage.self, from: bytes)
        try require(record.id.uuidString == page && record.revision == revision, "wrong stored page or revision")
        try require(try record.ink == Marks.write(marks), "wrong stored stroke order, style or positions")
        try require(canvas.drawing.strokes == marks, "canvas diverged from stored drawing")
        try require(try file(other) == originalNeighbor, "neighbor changed")
    }

    func command(_ action: String, path: String = "", captured: String? = nil,
                 id: String? = nil, expect: Bool = true) async throws {
        let prior = await ticket()
        let request = ["op": "lasso", "action": action, "page": id ?? page, "ticket": captured ?? prior, "path": path]
        let response = await call(scoped(request))
        try require(response["ok"] as? Bool == expect, "\(action) expected \(expect), got \(response)")
        if expect { try require(await ticket() != prior, "replayable \(action)") }
    }

    func history(_ op: String, _ expected: [Mark], revision: UInt64) async throws {
        let request = await scoped(["op": op, "page": page])
        let response = await call(request)
        try require(response["ok"] as? Bool == true, "history refused")
        guard let receipt = response["receipt"] as? [String: String], receipt == request as? [String: String]
        else { throw Mismatch(message: "wrong history receipt") }
        try verify(expected, revision: revision)
        try require(await selection()["count"] as? Int == 0, "history retained an obsolete selection")
    }

    // Optional transport for the pinned Exact plan regression. All product
    // requests still go through FolioInkModule.later. Test directives only
    // bind the emitted props or inspect the saved synthetic pages.
    func serve() async throws {
        while let line = readLine() {
            let req = try JSONSerialization.jsonObject(with: Data(line.utf8)) as! Message
            let response: Message
            switch req["test"] as? String {
            case "bind":
                let props = req["props"] as! [String: String]
                let previousCanvas = canvas
                let previousTool = canvas.tool is PKLassoTool
                let target = props["inkTool"] == "lasso"
                let before = module.context.changes
                let width = req["width"] as! Double, height = req["height"] as! Double
                instance.view.bounds.size = CGSize(width: width, height: height)
                canvas.bounds = instance.view.bounds
                try instance.setProps(props)
                instance.view.layoutSubviews()
                await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
                try require(canvas === previousCanvas && target == (canvas.tool is PKLassoTool), "wrong tool or remount")
                try require(canvas.isUserInteractionEnabled != target, "input owner mismatch")
                try require(target == previousTool || module.context.changes > before, "no writing refresh")
                if let drag = props["lassoDrag"], !drag.isEmpty {
                    let (paper, ink) = try layers()
                    try verify(Self.original, revision: 0)
                    let noHistory = await state()
                    try require(noHistory["canUndo"] as? Bool == false && noHistory["dirty"] as? Bool == false,
                                "drag staged an edit before release")
                    response = ["ok": true, "lifted": ink.marks.map { [Double($0.box.minX), Double($0.box.minY)] },
                                "fixed": paper.marks.map { [Double($0.box.minX), Double($0.box.minY)] }]
                } else {
                    try restored()
                    response = ["ok": true]
                }
            case "check":
                try verify(Self.pasted, revision: 6)
                response = ["ok": true]
            case nil:
                response = await call(req)
            default:
                throw Mismatch(message: "unknown test directive")
            }
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: response) + Data([10]))
        }
    }

    func checkLatePen(_ scenario: String) async throws {
        let old = canvas
        let original = old.drawing
        var correction = original
        correction.strokes.append(Mark("pen-final", 90, 100))
        old.delegate!.canvasViewDidBeginUsingTool(old)
        if !scenario.hasPrefix("prior-pen") { try set("lasso") }
        old.delegate!.canvasViewDidEndUsingTool(old)
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }

        if scenario == "before" {
            old.drawing = correction
            await module.drainFixtureQueue()
            try verify(correction.strokes, revision: 1)
            return
        }

        // Hold the replaced view until after the new writer's edit. Its
        // destroy callback can arrive later than the successor's attach.
        let prior = instance!
        if scenario == "replaced" || scenario.hasPrefix("prior-pen") {
            instance = nil
            try mount("lasso")
        }
        if scenario == "prior-pen-before" {
            let ticketBefore = await ticket()
            old.drawing = correction
            prior.destroy()
            await module.drainFixtureQueue()
            // This callback is AFTER the old owner retired. The "before"
            // control still persists a final correction on a live canvas.
            try verify(Self.original, revision: 0)
            let fresh = await ticket()
            try require(!fresh.isEmpty && fresh == ticketBefore, "retired Pen disturbed live selection")
            return
        }
        try await command("select", path: Self.loop)
        try await command("move", path: Self.drag)
        try verify(Self.moved, revision: 1)
        switch scenario {
        case "replaced", "prior-pen":
            old.drawing = correction
            prior.destroy()
        case "disabled":
            old.delegate!.canvasViewDidBeginUsingTool(old)
            try set("pen")
            try require(canvas.isUserInteractionEnabled && canvas.tool is PKInkingTool, "stale Begin stranded Pen")
        case "after":
            old.drawing = correction
        case "done":
            try set("pen")
            old.drawing = correction
        default:
            throw Mismatch(message: "unknown case")
        }
        // Wait for the real save queue, then check disk and canvas separately.
        await module.drainFixtureQueue()
        try verify(Self.moved, revision: 1)
        if scenario == "done" {
            var fresh = canvas.drawing
            fresh.strokes.append(Mark("new-pen", 90, 100))
            canvas.delegate!.canvasViewDidBeginUsingTool(canvas)
            canvas.drawing = fresh
            canvas.delegate!.canvasViewDidEndUsingTool(canvas)
            await module.drainFixtureQueue()
            try verify(fresh.strokes, revision: 2)
        }
    }

    static func latePenCases(_ root: URL) async throws {
        var failed = [String]()
        for name in ["before", "after", "replaced", "prior-pen", "prior-pen-before", "disabled", "done"] {
            let host = Mounted(root.appendingPathComponent(name))
            try await host.start(seed: true)
            do {
                try await host.checkLatePen(name)
                print("PASS Pen handoff \(name)")
            } catch {
                failed.append(name)
                print("FAIL Pen handoff \(name) \(error)")
            }
        }
        try require(failed.isEmpty, "Pen handoff failed \(failed)")
    }

    func guardOwnership() async throws {
        // A tool request can arrive while the old Pen still owns a stroke.
        // Check admission before and during the writer's own deferred pass.
        let live = canvas
        live.delegate!.canvasViewDidBeginUsingTool(live)
        try set("lasso")
        try require(await ticket().isEmpty, "Lasso took an active Pen contact")
        try require(live.tool is PKInkingTool && live.isUserInteractionEnabled, "interrupted Pen")
        live.delegate!.canvasViewDidEndUsingTool(live)
        var waiting: Message?
        module.later(["op": "state"], reply: ExactReply { waiting = $0 })
        try require((waiting?["selection"] as? Message)?["ticket"] as? String == "",
                    "ticket issued during the writer's deferred pass")
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        try require(canvas === live && !live.isUserInteractionEnabled, "two input owners after deferred switch")
        try require(await !ticket().isEmpty, "no fresh ticket after deferred switch")
        try await command("select", path: Self.loop)
        let before = try file(page)
        let old = await ticket()
        // Queue a move, then leave the tool before the writer can execute
        // it. A simultaneous second action must not be deferred to a later
        // ticket. No sleeps or assumed callback ordering.
        let delayed = await scoped(["op": "lasso", "page": page, "ticket": old,
                                "action": "move", "path": Self.drag])
        try preview(old)
        let refused: Message = await withCheckedContinuation { continuation in
            module.later(delayed, reply: ExactReply { continuation.resume(returning: $0) })
            precondition(live.alpha == 0, "release exposed the old drawing before queued paint")
            try! set("lasso")
            precondition(live.alpha == 0, "prop refresh exposed old drawing")
            var duplicate: Message?
            module.later(delayed, reply: ExactReply { duplicate = $0 })
            precondition(duplicate?["ok"] as? Bool == false, "queued duplicate was not refused immediately")
            try! set("pen")
            try! set("lasso")
        }
        try require(refused["ok"] as? Bool == false, "queued move escaped a tool change")
        try require(await ticket() != old, "tool round trip revived an obsolete ticket")
        try await command("select", path: Self.loop)
        let resized = await ticket()
        canvas.contentOffset.x += 5
        instance.view.layoutSubviews()
        canvas.contentOffset.x -= 5
        instance.view.layoutSubviews()
        try await command("move", path: Self.drag, captured: resized, expect: false)

        try await command("select", path: Self.loop)
        let stale = await ticket()
        try preview(stale)
        _ = try layers()
        for id in [other, page] {
            let opened = await call(scoped(["op": "openPage", "page": id]))
            try require(opened["ok"] as? Bool == true, "legitimate page transition refused")
            visit = await state()["visit"] as! String
            try set("lasso", page: id)
            try restored()
            try require(await state()["active"] as? String == id, "page selection drift")
            try await command("move", path: Self.drag, captured: stale, expect: false)
            try require(await selection()["count"] as? Int == 0, "selection survived a page visit")
        }

        try await command("select", path: Self.loop)
        let detached = await ticket()
        let oldCanvas = canvas
        try preview(detached)
        _ = try layers()
        try mount("lasso")
        try require(oldCanvas.alpha == 1, "retired canvas retained a hidden drawing")
        try restored()
        try await command("move", path: Self.drag, captured: detached, expect: false)
        try await command("select", path: Self.loop)
        try await command("cancel")
        try await command("move", path: Self.drag, expect: false)
        try require(try file(page) == before, "rejected gesture wrote the page")
        try require(await state()["canUndo"] as? Bool == false, "rejected gesture added history")
        try verify(Self.original, revision: 0)
        try set("pen")
        print("PASS live Pen guard, queued exit, duplicate, viewport round-trip, A/B/A, remount and cancel preserve bytes and history")
    }

    func rejectFailedWrite(_ action: String) async throws {
        try set("lasso")
        try await command("select", path: Self.loop)
        let path = action == "resize" ? "br:66,64 98,92" : action == "move" ? Self.drag : ""
        if !path.isEmpty {
            try preview(await ticket(), path)
            _ = try layers()
        }
        let initial = try file(page)
        let folder = root.appendingPathComponent("folio-pages")
        let parked = root.appendingPathComponent("parked")
        try FileManager.default.moveItem(at: folder, to: parked)
        try await command(action == "resize" ? "move" : action, path: path, expect: false)
        try restored()
        let unsaved = await state()
        try require(unsaved["dirty"] as? Bool == true && unsaved["failed"] as? Bool == true,
                    "failed store was reported saved")
        try require(await ticket().isEmpty, "pending edit admitted more lasso input")
        var staged = action == "move" ? Self.moved : [Self.original[1], Self.original[3]]
        if action == "resize" {
            staged = Self.original
            for i in [0, 2] {
                staged[i] = Marks.scaled(staged[i], around: CGPoint(x: 18, y: 24), factor: 2)
            }
        }
        try require(canvas.drawing.strokes == staged && unsaved["canUndo"] as? Bool == true,
                    "pending edit lost drawing or original history")
        try FileManager.default.moveItem(at: parked, to: folder)
        try require(try file(page) == initial, "failed save damaged the original")
        try require(try file(other) == originalNeighbor, "failed save changed the neighbor")
        let result = await call(scoped(["op": "retry", "page": page]))
        try require(result["ok"] as? Bool == true, "retry refused")
        try verify(staged, revision: 1)
        try await history("undo", Self.original, revision: 2)
        print("PASS unavailable directory refused \(action), preserved pending edit, Undo history, original and neighbor")
    }

    // The drawing recognizer can own a touch before the tool delegate begins.
    // Supply that observation on either side of the writer's queue hop.
    private func rejectHeldHistory(_ op: String, eraser: Bool = false) async throws {
        let live = canvas
        let original = live.drawing
        let before = try file(page)
        let gesture = live.drawingGestureRecognizer
        try require(live.isUserInteractionEnabled && (eraser ? live.tool is PKEraserTool : live.tool is PKInkingTool),
                    "wrong drawing tool before history")
        for atAdmission in [true, false] {
            let request = await scoped(["op": op, "page": page])
            let phase = atAdmission ? "at admission" : "in the queue"
            gesture.numberOfTouches = atAdmission ? 1 : 0
            var reply: Message?
            module.later(request, reply: ExactReply { reply = $0 })
            let locked = !live.isUserInteractionEnabled
            gesture.numberOfTouches = atAdmission ? 0 : 1
            await module.drainFixtureQueue()
            gesture.numberOfTouches = 0
            try require(await call(request)["ok"] as? Bool == false, "held request revived after lift")
            try require(reply?["ok"] as? Bool == false, "\(op) accepted drawing touch \(phase)")
            try require(locked != atAdmission && live === canvas && live.isUserInteractionEnabled &&
                        live.drawing == original, "\(op) disturbed the active canvas \(phase)")
            try require(try file(page) == before && file(other) == originalNeighbor,
                        "\(op) changed a saved page \(phase)")
        }
    }

    private func challengeHistoryTickets() async throws {
        let undo = await scoped(["op": "undo", "page": page])
        let redo = await scoped(["op": "redo", "page": page])
        guard let a = undo["ticket"] as? String, let b = redo["ticket"] as? String,
              !a.isEmpty, !b.isEmpty, a != b else { throw Mismatch(message: "missing distinct tickets") }
        let before = try file(page)
        var wrong = undo
        wrong["op"] = "redo"
        try require(await call(wrong)["ok"] as? Bool == false, "Undo ticket authorized Redo")
        wrong["ticket"] = nil
        try require(await call(wrong)["ok"] as? Bool == false, "bare Redo accepted")
        let refreshed = await state()
        try require(refreshed["undoTicket"] as? String == a && refreshed["redoTicket"] as? String == b,
                    "refresh or stale command consumed current tickets")
        try require(try file(page) == before, "foreign ticket wrote a page")
    }

    // Simulate cancellation by restoring the drawing on the same test canvas.
    // The host supplies this order and cannot establish PencilKit timing.
    func ordinaryHistory(seed: Bool) async throws {
        let one = Self.original + [Mark("first", 100, 40)]
        let two = one + [Mark("second", 120, 40)]
        var erased = two
        erased.remove(at: 2)
        func contact(_ marks: [Mark]) {
            let live = canvas
            live.delegate!.canvasViewDidBeginUsingTool(live)
            live.drawing.strokes = marks
            live.delegate!.canvasViewDidEndUsingTool(live)
        }

        guard seed else {
            try verify(erased, revision: 8)
            let cold = await state()
            try require(cold["canUndo"] as? Bool == false && cold["canRedo"] as? Bool == false,
                        "reopen inherited an obsolete history")
            try require(cold["undoTicket"] as? String == "" && cold["redoTicket"] as? String == "",
                        "cold reopen inherited history tickets")
            let edited = erased + [Mark("fresh", 95, 90)]
            contact(edited)
            await module.drainFixtureQueue()
            try verify(edited, revision: 9)
            try await history("undo", erased, revision: 10)
            try await history("redo", edited, revision: 11)
            print("PASS cold reopen preserved the erase, accepted fresh Pen and Undo/Redo, neighbor exact")
            return
        }

        // There is no yield between contacts. One saved drawing must still
        // have two Undo steps, and a duplicate button request gets only one.
        contact(one)
        contact(two)
        await module.drainFixtureQueue()
        try verify(two, revision: 1)
        try await rejectHeldHistory("undo")
        let undo = await scoped(["op": "undo", "page": page])
        var duplicate: Message?
        let reply: Message = await withCheckedContinuation { continuation in
            module.later(undo, reply: ExactReply { continuation.resume(returning: $0) })
            module.later(undo, reply: ExactReply { duplicate = $0 })
        }
        try require(reply["ok"] as? Bool == true && duplicate?["ok"] as? Bool == false,
                    "two rapid Undo deliveries were not accepted exactly once")
        try require(await call(undo)["ok"] as? Bool == false, "replayed Undo after save was accepted")
        try verify(one, revision: 2)
        try await history("undo", Self.original, revision: 3)
        try await rejectHeldHistory("redo")
        try await history("redo", one, revision: 4)
        print("PASS rapid Pen retained two Undo steps, busy Undo/Redo and duplicate Undo refused")

        try await challengeHistoryTickets()
        let before = try file(page)
        let redo = await scoped(["op": "redo", "page": page])
        try set("eraser")
        let live = canvas
        try require(live.tool is PKEraserTool && live.isUserInteractionEnabled, "missing Eraser")
        let original = live.drawing
        live.delegate!.canvasViewDidBeginUsingTool(live)
        live.drawing.strokes.remove(at: 1)
        try require(await call(redo)["ok"] as? Bool == false, "Redo interrupted an erase")
        try require(try file(page) == before, "erase saved during contact")
        live.delegate!.canvasViewDidEndUsingTool(live)
        await module.drainFixtureQueue()
        try verify(one.filter { $0.ink != "cross" }, revision: 5)
        try require(await state()["canRedo"] as? Bool == false, "erase left old Redo active")
        let oldUndo = await scoped(["op": "undo", "page": page])
        live.drawing = original
        await module.drainFixtureQueue()
        try require(try file(page) == before, "restoration changed the original record")
        try verify(one, revision: 4)

        // Keep the same canvas, page and visit. Erase a different mark at
        // the reused revision, then deliver the first Undo exactly once.
        let different = one.filter { $0.ink != "red" }
        contact(different)
        await module.drainFixtureQueue()
        try verify(different, revision: 5)
        try require(canvas === live, "second erase replaced the canvas")
        try require(await call(oldUndo)["ok"] as? Bool == false, "old Undo changed a different erase at revision 5")
        try verify(different, revision: 5)
        live.drawing = original
        await module.drainFixtureQueue()
        try require(await state()["canRedo"] as? Bool == true, "restoration lost Redo")

        let oldRedo = await scoped(["op": "redo", "page": page])
        contact(different)
        await module.drainFixtureQueue()
        try verify(different, revision: 5)
        live.drawing = original
        await module.drainFixtureQueue()
        let current = await state()["redoTicket"] as? String
        try require(current != nil && current != "" && current != oldRedo["ticket"] as? String,
                    "restoration reused the old Redo ticket")
        try require(await call(oldRedo)["ok"] as? Bool == false, "old Redo changed a later restoration at revision 4")
        try require(await state()["redoTicket"] as? String == current, "delayed Redo consumed the fresh ticket")
        try require(try file(page) == before, "replayed history changed the restored file")
        try verify(one, revision: 4)
        try await history("redo", two, revision: 5)
        print("PASS single delayed Undo and Redo refused across restored revisions, fresh Redo committed")
        print("PASS held Redo refused, restored Eraser contact recovered the file, revision and prior Redo")

        try require(canvas.tool is PKEraserTool && canvas.isUserInteractionEnabled, "history dropped Eraser")
        contact(erased)
        await module.drainFixtureQueue()
        try verify(erased, revision: 6)
        try await rejectHeldHistory("undo", eraser: true)
        let queued = await scoped(["op": "undo", "page": page])
        var answer: Message?
        module.later(queued, reply: ExactReply { answer = $0 })
        try require(!canvas.isUserInteractionEnabled, "Undo was not queued")
        try mount("eraser")
        await module.drainFixtureQueue()
        try require(answer?["ok"] as? Bool == false, "queued Undo crossed canvas replacement")
        try verify(erased, revision: 6)
        try await history("undo", two, revision: 7)
        try await rejectHeldHistory("redo", eraser: true)
        try await history("redo", erased, revision: 8)
        print("PASS Eraser refused busy Undo/Redo, idle history changed only the middle mark, neighbor exact")
    }

    func cutAndTransfer() async throws {
        let mounted = canvas
        let before = try file(page)
        try set("lasso")
        try await command("cut", expect: false)
        try await command("select", path: Self.loop)
        let canceled = await ticket()
        try await command("cancel")
        try await command("select", path: Self.loop)
        try await command("cut", captured: canceled, expect: false)
        try await command("cut", path: Self.drag, expect: false)
        try await command("cut", id: other, expect: false)
        try require(try file(page) == before, "invalid Cut changed the source")
        let used = await ticket()
        try await command("cut")
        try await command("cut", captured: used, expect: false)
        let survivors = [Self.original[1], Self.original[3]]
        try verify(survivors, revision: 1)
        let cleared = await selection()
        try require(canvas === mounted && cleared["count"] as? Int == 0 && cleared["canPaste"] as? Bool == true,
                    "Cut replaced canvas, kept selection or lost clipboard")
        try await history("undo", Self.original, revision: 2)
        try await history("redo", survivors, revision: 3)
        let source = try file(page)
        let originalPage = page
        let stale = await ticket()
        let opened = await call(scoped(["op": "openPage", "page": other]))
        try require(opened["ok"] as? Bool == true, "could not open paste destination")
        visit = await state()["visit"] as! String
        page = other
        other = originalPage
        originalNeighbor = source
        try set("lasso")
        try await command("paste", captured: stale, expect: false)
        try verify(Self.witness, revision: 0)
        try await command("paste")
        let result = Self.witness + [Mark("blue", 28, 34), Mark("red", 40, 44)]
        try verify(result, revision: 1)
        try await history("undo", Self.witness, revision: 2)
        try await history("redo", result, revision: 3)
        print("PASS Cut selected 2/4, Undo/Redo on source, paste across page visits, destination Undo/Redo and exact neighbor")
    }

    func checkResize() async throws {
        try set("lasso")
        try await command("select", path: Self.loop)
        let path = "br:66,64 98,92"
        let ticket = await ticket()
        try preview(ticket, path)
        let (paper, ink) = try layers()
        try require(ink.marks.map(\.box.origin) == [CGPoint(x: 26, y: 28), CGPoint(x: 74, y: 68)] &&
                    paper.marks.count == 2, "resize preview drift")
        try verify(Self.original, revision: 0)
        try await command("move", path: path)
        try restored()
        var expected = Self.original
        for i in [0, 2] {
            expected[i] = Marks.scaled(expected[i], around: CGPoint(x: 18, y: 24), factor: 2)
        }
        try verify(expected, revision: 1)
        try await history("undo", Self.original, revision: 2)
        try await history("redo", expected, revision: 3)
        print("PASS anchored group resize, preview, fixed neighbors, single Undo and Redo")
    }

    func checkDrag() async throws {
        try set("lasso")
        try await command("select", path: Self.loop)
        let selected = await ticket()
        let before = try file(page)
        let live = canvas
        try preview(selected, "30,32 60,40")
        let (paper, ink) = try layers()
        try require(paper.image?.strokes == [Self.original[1], Self.original[3]] &&
                    ink.image?.strokes == [Self.original[0], Self.original[2]], "wrong partition or style")
        try require(paper.image?.scale == 4 && ink.image?.scale == 4, "wrong zoom times pixel scale")
        try require(paper.marks.map(\.box.origin) == [CGPoint(x: 18, y: 40), CGPoint(x: 270, y: 150)],
                    "crossing or outside stroke moved")
        try require(ink.marks.map(\.box.origin) == [CGPoint(x: 56, y: 36), CGPoint(x: 80, y: 56)],
                    "ink did not follow the held offset")
        for step in 1...64 {
            try preview(selected, "30,32 \(30 + step),\(32 + step)")
            let (samePaper, sameInk) = try layers()
            try require(samePaper === paper && sameInk === ink && canvas === live, "rebuilt on pointer move")
            try require(ink.marks[0].box.minX == CGFloat(26 + step), "drag accumulated stale translations")
        }
        try require(try file(page) == before, "wrote before release")
        try verify(Self.original, revision: 0)
        try require(await ticket() == selected, "preview consumed the ticket")
        try require(await state()["canUndo"] as? Bool == false, "preview entered history")
        for invalid in ["30,32 30,32", "30,32 401,55", "140,100 155,105", "30,32 nan,10"] {
            try preview(selected, invalid)
            try restored()
            try preview(selected)
        }
        try await command("move", path: "30,32 399,299", expect: false)
        try restored()
        try preview(selected)
        try restored()
        try preview(await ticket())
        _ = try layers()
        try await command("cancel")
        try restored()
        try await command("select", path: Self.loop)
        let obsolete = await ticket()
        try preview(obsolete)
        canvas.zoomScale = 1
        instance.view.layoutSubviews()
        try restored()
        try preview(obsolete)
        try restored()
        canvas.zoomScale = 1.5
        canvas.contentOffset = CGPoint(x: -3, y: 6)
        instance.view.layoutSubviews()
        try await command("select", path: Self.loop)
        try preview(await ticket(), "30,32 45,41")
        let (fixed, lifted) = try layers()
        try require(fixed.marks[0].box.origin == CGPoint(x: 24, y: 39) &&
                    lifted.marks[0].box.origin == CGPoint(x: 45, y: 39), "fractional zoom or negative inset drift")
        try set("pen")
        canvas.zoomScale = 2
        canvas.contentOffset = CGPoint(x: 10, y: 20)
        instance.view.layoutSubviews()
        try restored()
        try require(try file(page) == before, "refusal or cancellation wrote the page")
        try verify(Self.original, revision: 0)
        print("PASS held 2x drag, 64 samples, partition, origin, cache, rejected drop, cancellation and zoom restored")
    }

    func write() async throws {
        let pen = canvas
        try set("lasso")
        try require(canvas === pen && canvas.tool is PKLassoTool && !canvas.isUserInteractionEnabled,
                    "tool switch replaced the canvas or left two input owners")
        let first = await ticket()
        try set("lasso")
        try require(await ticket() == first && !first.isEmpty, "missing or unstable ticket")
        try await command("select", path: Self.loop)
        try require(await selection()["count"] as? Int == 2, "loop must select blue and red only")
        try await command("move", path: Self.drag, captured: first, expect: false)
        try await command("move", path: Self.drag, id: other, expect: false)
        try verify(Self.original, revision: 0)
        try preview(await ticket())
        _ = try layers()
        try await command("move", path: Self.drag)
        try restored()
        try verify(Self.moved, revision: 1)
        try await command("copy")
        try verify(Self.moved, revision: 1)
        let used = await ticket()
        try await command("paste")
        try await command("paste", captured: used, expect: false)
        try require(canvas === pen, "move or paste replaced the live canvas")
        try verify(Self.pasted, revision: 2)
        try await history("undo", Self.moved, revision: 3)
        try await history("undo", Self.original, revision: 4)
        try await history("redo", Self.moved, revision: 5)
        try await history("redo", Self.pasted, revision: 6)
        print("PASS two selected, same canvas for move/copy/paste, no replay, undo twice and redo twice, neighbor exact")
    }

    func reopen() async throws {
        try verify(Self.pasted, revision: 6)
        try set("lasso")
        try require(await selection()["canPaste"] as? Bool == false, "private clipboard survived process exit")
        try await command("select", path: "83,69 93,69 93,77 83,77")
        try require(await selection()["count"] as? Int == 1, "pasted ink no longer selectable")
        try await command("move", path: "90,72 100,82")
        var expected = Self.pasted
        expected[4] = Mark("blue", 53, 49)
        try verify(expected, revision: 7)
        try set("pen")
        try require(canvas.isUserInteractionEnabled && canvas.tool is PKInkingTool, "no Pen fallback")
        print("PASS separate process opened revision 6, moved pasted blue only at 7 and returned to Pen")
    }
}

private extension Array {
    var only: Element { precondition(count == 1); return self[0] }
}

@main @MainActor
private enum MountCheck {
    static func main() async throws {
        let m = Mounted(URL(fileURLWithPath: CommandLine.arguments[2]))
        let mode = CommandLine.arguments[1]
        let seed = mode != "reopen"
        let fixture = m.root.appendingPathComponent("mount-mode")
        do {
            try await m.start(seed: seed)
            if seed { try Data(mode.utf8).write(to: fixture) }
            if mode == "entry" { return try await m.serve() }
            if seed {
                try await Mounted.latePenCases(m.root.appendingPathComponent("handoff"))
                let size = Mounted(m.root.appendingPathComponent("resize"))
                try await size.start(seed: true)
                try await size.checkResize()
                try await m.checkDrag()
                try await m.guardOwnership()
                try await m.write()
                let cut = Mounted(m.root.appendingPathComponent("cut"))
                try await cut.start(seed: true)
                try await cut.cutAndTransfer()
                for action in ["move", "cut", "resize"] {
                    let failure = Mounted(m.root.appendingPathComponent("failure-\(action)"))
                    try await failure.start(seed: true)
                    try await failure.rejectFailedWrite(action)
                }
            } else {
                // Only the Exact entry seeds a single notebook. A missing
                // ordinary notebook must still fail a regular writer reopen.
                let producer = try String(contentsOf: fixture, encoding: .utf8)
                try require(producer == "entry" || producer == "write", "unknown mount fixture")
                try await m.reopen()
                if producer == "entry" { return }
            }
            let writer = Mounted(m.root.appendingPathComponent("ordinary"))
            try await writer.start(seed: seed)
            try await writer.ordinaryHistory(seed: seed)
            let eraser = Mounted(m.root.appendingPathComponent("eraser"))
            try await eraser.eraserModes(seed: seed)
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }
}
