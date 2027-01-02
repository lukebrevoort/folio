import Foundation
import Glibc

// Real writer, save queue and files. The gesture samples, eraser readback
// and stroke-local notch are Linux doubles, not PencilKit raster evidence.
private struct EraserFailure: Error { let message: String }
private func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw EraserFailure(message: message) }
}

// Count PageStore's atomic replacements, including writes of identical bytes.
private final class PageWrites {
    private let fd = inotify_init1(Int32(IN_NONBLOCK))
    init(_ root: URL) throws {
        let path = root.appendingPathComponent("folio-pages").path
        try expect(fd >= 0 && inotify_add_watch(fd, path, UInt32(IN_MOVED_TO)) >= 0,
                   "could not watch page writes")
    }
    deinit { close(fd) }
    func check(_ count: Int) throws {
        var events = [UInt8](repeating: 0, count: 4096)
        let bytes = read(fd, &events, events.count)
        if bytes < 0 {
            try expect(errno == EAGAIN && count == 0, "expected \(count) page writes, found no event")
            return
        }
        var offset = 0, writes = 0
        while offset < bytes {
            let event = events.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: inotify_event.self) }
            try expect(event.mask == IN_MOVED_TO, "unexpected file event")
            offset += MemoryLayout<inotify_event>.size + Int(event.len)
            writes += 1
        }
        try expect(writes == count, "expected \(count) page writes, observed \(writes)")
    }
}

// Negative control: preserve all extents, order and ink names, but lose
// the interior mask in the archive. Reject before staging any edit.
private enum LossyArchive: LassoArchive {
    static func read(_ data: Data) throws -> [Mark] { try Marks.read(data) }
    static func write(_ strokes: [Mark]) throws -> Data {
        try Marks.write(strokes.map { stroke in
            var flattened = stroke
            flattened.notch = nil
            return flattened
        })
    }
    static func scaled(_ stroke: Mark, around anchor: CGPoint, factor: CGFloat) -> Mark {
        Marks.scaled(stroke, around: anchor, factor: factor)
    }
    static func translated(_ stroke: Mark, by delta: CGSize) -> Mark { Marks.translated(stroke, by: delta) }
    static func bounds(_ stroke: Mark) -> CGRect { stroke.box }
    static func hasMask(_ stroke: Mark) -> Bool { stroke.notch != nil }
    static func sameMask(_ lhs: Mark, _ rhs: Mark) -> Bool { lhs.notch == rhs.notch }
}

extension Mounted {
    private func rejectMaskLoss(_ stroke: Mark) async throws {
        let book = try InkNotebook(directory: root.appendingPathComponent("lossy"))
        let bytes = try Marks.write([stroke])
        try await book.resume(blank: bytes)
        let id = book.active!, lasso = InkLasso<LossyArchive>(notebook: book)
        let viewport = LassoViewport(offset: .zero, size: canvas.bounds.size, scale: 1)
        func ticket() -> String { lasso.frame(in: book, canvas: canvas, viewport: viewport)!.ticket }
        let refuse: @MainActor (InkPages.Edit, Data) async throws -> Void = { _, _ in
            throw EraserFailure(message: "same-bounds mask loss reached the writer")
        }
        try await lasso.perform(.select, path: "60,30 130,30 130,70 60,70", ticket: ticket(),
                                page: id, in: book, canvas: canvas, viewport: viewport, save: refuse)
        try await lasso.perform(.copy, path: "", ticket: ticket(), page: id,
                                in: book, canvas: canvas, viewport: viewport, save: refuse)
        for action in [InkLasso<LossyArchive>.Action.move, .paste, .cut] {
            do {
                try await lasso.perform(action, path: action == .move ? "90,50 110,60" : "",
                                        ticket: ticket(), page: id, in: book, canvas: canvas,
                                        viewport: viewport, save: refuse)
                throw EraserFailure(message: "accepted a missing interior mask")
            } catch LassoError.invalidArchive {}
        }
        let original = book.pages.snapshot(for: id)!
        try expect(original.archive == bytes && !original.canUndo && !original.pending, "mask loss staged an edit")
        print("PASS same-bounds mask loss refused before history or save")
    }

    private func eraserState() async -> Message {
        await call(["op": "state", "eraserModes": true])
    }

    private func choice(_ mode: String) async -> [String: String] {
        let s = await eraserState()
        return ["op": "eraserMode", "mode": mode, "ticket": s["eraserTicket"] as? String ?? "",
                "book": bookID, "visit": visit, "page": page, "revision": s["revision"] as! String]
    }

    private func choose(_ request: [String: String], accepted: Bool) async throws {
        let reply = await call(request)
        try expect(reply["ok"] as? Bool == accepted, "wrong eraser decision \(reply)")
        if accepted {
            try expect(reply["receipt"] as? [String: String] == request, "wrong tool receipt")
            try expect(await eraserState()["eraserMode"] as? String == request["mode"], "wrong confirmed mode")
        } else {
            try expect(reply["receipt"] == nil, "refusal issued a receipt")
        }
    }

    private func contact(_ marks: [Mark], swipe: Bool = false) async {
        let live = canvas
        live.delegate!.canvasViewDidBeginUsingTool(live)
        live.drawing.strokes = marks
        live.delegate!.canvasViewDidEndUsingTool(live)
        if swipe { swipeLeft() }
        await module.drainFixtureQueue()
    }

    private func swipeLeft() {
        let g = canvas.gestureRecognizers!.first!
        let touch = UITouch()
        touch.point = CGPoint(x: 250, y: 150)
        let event = UIEvent(allTouches: [touch])
        g.touchesBegan([touch], with: event)
        touch.point.x -= 100
        g.touchesEnded([touch], with: event)
        g.reset()
    }

    // A props change may race an unreported cancellation, or End can
    // precede the recognizer releasing its last touch. No second props
    // update is guaranteed. Supply either an idle read or a new hit test.
    private func heldHandoff() async throws {
        let live = canvas
        for began in [false, true] {
            for refresh in [true, false] {
                for toPixel in [false, true] {
                    let wants = toPixel ? "eraser" : "pen"
                    live.drawingGestureRecognizer.numberOfTouches = 1
                    if began { live.delegate!.canvasViewDidBeginUsingTool(live) }
                    try set(wants)
                    if began { live.delegate!.canvasViewDidEndUsingTool(live) }
                    await module.drainFixtureQueue()
                    try expect((live.tool is PKInkingTool) == toPixel, "changed tool while touch still held")
                    live.drawingGestureRecognizer.numberOfTouches = 0
                    if refresh {
                        _ = await eraserState()
                    } else {
                        _ = instance.view.hitTest(CGPoint(x: 50, y: 50), with: nil)
                    }
                    let ready = toPixel ? (live.tool as? PKEraserTool)?.eraserType == .bitmap : live.tool is PKInkingTool
                    try expect(ready && live === canvas && live.isUserInteractionEnabled,
                               "old tool at next input: began=\(began), state=\(refresh), wanted=\(wants)")
                }
            }
        }
    }

    // The writer must not require a hit test or a state refresh between
    // contacts. Direct delegate injections deliberately skip both.
    private func noIdleObservation(pixel: Bool) async throws {
        try await start(seed: true)
        let one = Self.original + [Mark("redo", 80, 115)]
        await contact(one)
        try await history("undo", Self.original, revision: 2)
        try set("eraser")
        if pixel { try await choose(choice("pixel"), accepted: true) }
        let live = canvas, before = try file(page), writes = try PageWrites(root)
        let wrongPen = Self.original + [Mark("stale", 95, 105)]
        let wrongErase = Array(Self.original.dropFirst())
        for route in ["gap", "continuous", "early End", "round trip"] {
            for toPen in [true, false] {
                let from = toPen ? "eraser" : "pen", desired = toPen ? "pen" : "eraser"
                let label = "pixel=\(pixel) route=\(route) target=\(desired)"
                try set(from)
                let gesture = live.drawingGestureRecognizer
                _ = instance.view.hitTest(CGPoint(x: 50, y: 50), with: nil)
                gesture.numberOfTouches = 1
                if route == "early End" { live.delegate!.canvasViewDidBeginUsingTool(live) }
                try set(desired)
                if route == "round trip" { try set(from) }
                if route == "early End" {
                    try expect(live.isUserInteractionEnabled, "interrupted admitted contact \(label)")
                    live.delegate!.canvasViewDidEndUsingTool(live)
                }
                await module.drainFixtureQueue()
                try expect((live.tool is PKEraserTool) == toPen, "switched under held contact \(label)")
                // A continuous touch may have hit the canvas before the
                // switch. Other routes deliberately omit an idle refresh.
                if route != "continuous" {
                    gesture.numberOfTouches = 0
                    gesture.numberOfTouches = 1
                }
                let blocked = !live.isUserInteractionEnabled
                live.delegate!.canvasViewDidBeginUsingTool(live)
                live.drawing.strokes = toPen ? wrongErase : wrongPen
                gesture.numberOfTouches = 0
                live.delegate!.canvasViewDidEndUsingTool(live)
                await module.drainFixtureQueue()
                try expect(try file(page) == before, "old tool wrote a new edit \(label)")
                live.drawing.strokes = wrongPen
                await module.drainFixtureQueue()
                try expect(blocked && live === canvas, "old tool still admitted input \(label)")
                try verify(Self.original, revision: 2)
                try expect(await state()["canRedo"] as? Bool == true, "refusal lost Redo \(label)")
                let erasing = (live.tool as? PKEraserTool)?.eraserType == (pixel ? .bitmap : .vector)
                let final = route == "round trip" ? from : desired
                try expect(live.isUserInteractionEnabled && (final == "pen" ? live.tool is PKInkingTool : erasing),
                           "requested tool unavailable after release \(label)")
            }
        }
        try writes.check(0)
        // A refused Begin must not suppress the next acknowledged contact.
        try set("eraser")
        await contact(wrongErase)
        try writes.check(1)
        try verify(wrongErase, revision: 3)
        try await history("undo", Self.original, revision: 4)
        try await history("redo", wrongErase, revision: 5)
        print("PASS no idle observation, stale Begin and late change refused, preserved Redo, fresh edit \(pixel ? "Pixel" : "Stroke")")
    }

    private func preserveAdmittedStroke() async throws {
        try await start(seed: true)
        let live = canvas, writes = try PageWrites(root)
        let gesture = live.drawingGestureRecognizer
        let one = Self.original + [Mark("finish", 129, 10)]
        gesture.numberOfTouches = 1
        live.delegate!.canvasViewDidBeginUsingTool(live)
        live.drawing.strokes = one
        try set("eraser")
        try set("pen")
        try set("eraser")
        try expect(live.isUserInteractionEnabled && live.tool is PKInkingTool, "held Pen lost ownership")
        try writes.check(0)
        live.delegate!.canvasViewDidEndUsingTool(live)
        await module.drainFixtureQueue()
        try verify(one, revision: 1)
        try writes.check(1)
        try expect(!live.isUserInteractionEnabled, "early End reopened an unconfirmed tool")
        gesture.numberOfTouches = 0
        _ = instance.view.hitTest(CGPoint(x: 50, y: 50), with: nil)
        try expect(live.isUserInteractionEnabled && live.tool is PKEraserTool, "did not hand off to Stroke")

        gesture.numberOfTouches = 1
        live.delegate!.canvasViewDidBeginUsingTool(live)
        live.drawing.strokes = Self.original
        try set("pen")
        try expect(live.isUserInteractionEnabled && live.tool is PKEraserTool, "interrupted admitted Stroke")
        gesture.numberOfTouches = 0
        live.delegate!.canvasViewDidEndUsingTool(live)
        await module.drainFixtureQueue()
        try verify(Self.original, revision: 2)
        try writes.check(1)
        try expect(live.isUserInteractionEnabled && live.tool is PKInkingTool, "missing fresh Pen")
        // Retire a pending canvas and force callbacks from its saved delegate.
        gesture.numberOfTouches = 1
        try set("eraser")
        let previous = live.delegate!
        try mount("pen")
        previous.canvasViewDidBeginUsingTool(live)
        live.drawing.strokes = one
        previous.canvasViewDrawingDidChange(live)
        previous.canvasViewDidEndUsingTool(live)
        await module.drainFixtureQueue()
        try verify(Self.original, revision: 2)
        try writes.check(0)
        await contact(one)
        try verify(one, revision: 3)
        try writes.check(1)
        print("PASS admitted Pen and Stroke complete once across rapid switches, remount rejects old callbacks")
    }

    // A mode command differs from a tool prop. Refuse the command outright
    // during a stroke, leave the active tool alone and require a fresh choice.
    private func heldModeChange(_ full: [Mark], _ partial: [Mark]) async throws {
        try await start(seed: true)
        await contact(full)
        try set("eraser")
        try await choose(choice("pixel"), accepted: true)
        let live = canvas, writes = try PageWrites(root)
        for (target, result) in [("stroke", partial), ("pixel", Self.original)] {
            let request = await choice(target)
            try expect(request["ticket"] != "", "missing pre-contact ticket")
            live.drawingGestureRecognizer.numberOfTouches = 1
            live.delegate!.canvasViewDidBeginUsingTool(live)
            live.drawing.strokes = result
            try await choose(request, accepted: false)
            let held = await eraserState()
            let original = target == "stroke" ? "pixel" : "stroke"
            try expect(held["eraserMode"] as? String == original && held["eraserTicket"] as? String == "" &&
                       live.isUserInteractionEnabled, "mode command disturbed the active stroke")
            try writes.check(0)
            live.drawingGestureRecognizer.numberOfTouches = 0
            live.delegate!.canvasViewDidEndUsingTool(live)
            await module.drainFixtureQueue()
            try writes.check(1)
            try verify(result, revision: target == "stroke" ? 2 : 3)
            try await choose(request, accepted: false)
            try expect(await eraserState()["eraserMode"] as? String == original, "held command applied later")
            try await choose(choice(target), accepted: true)
            try writes.check(0)
        }
        print("PASS Pixel to Stroke and back refuse held changes, current contact saves once, only fresh choice accepted")
    }

    private func checkModeBoundary() async throws {
        let writes = try PageWrites(root)
        // First tool selection is a props update. A canvas that kept Pen
        // must neither expose Pixel nor draw through the failed selection.
        try set("pen")
        canvas.refuseEraser = true
        try set("eraser")
        let refused = await eraserState()
        try expect(refused["eraserMode"] as? String == "" && refused["eraserTicket"] as? String == "" &&
                   !canvas.isUserInteractionEnabled, "uninstalled Eraser exposed a mode or accepted ink")
        await contact(Self.original + [Mark("declined-pen", 73, 101)])
        try verify(Self.original, revision: 0)
        canvas.refuseEraser = false
        try set("pen")
        try set("eraser")
        let stale = await choice("pixel")
        try mount("eraser")
        try await choose(stale, accepted: false)
        let live = canvas
        // A temporary loss of the binding must retire a held control even
        // if the same canvas, visit and revision become eligible again.
        for delivered in [true, false] {
            let displaced = await choice("pixel")
            try set("eraser", page: other)
            try expect(!live.isUserInteractionEnabled, "test never disabled the current canvas")
            if delivered { try await choose(displaced, accepted: false) }
            try set("eraser")
            try expect(canvas === live && live.isUserInteractionEnabled, "test replaced the original canvas")
            try expect(await choice("pixel")["ticket"] != displaced["ticket"],
                       "prior Pixel choice revived after binding returned")
            try await choose(displaced, accepted: false)
        }
        // A hidden canvas can refuse a packet without receiving new props.
        let hidden = await choice("pixel")
        live.isHidden = true
        try await choose(hidden, accepted: false)
        live.isHidden = false
        try await choose(hidden, accepted: false)
        try await choose(choice("pixel"), accepted: true)
        try await choose(choice("stroke"), accepted: true)
        let observed = await choice("pixel")
        live.isHidden = true
        try expect(await eraserState()["eraserTicket"] as? String == "", "hidden canvas offered a choice")
        live.isHidden = false
        try expect(await choice("pixel")["ticket"] != observed["ticket"], "state observation revived a hidden choice")
        try await choose(observed, accepted: false)
        let priorLayout = await choice("pixel")
        let frame = live.bounds
        live.bounds = .zero
        instance.view.layoutSubviews()
        live.bounds = frame
        instance.view.layoutSubviews()
        try await choose(priorLayout, accepted: false)
        let current = await choice("pixel")
        for (field, value) in [("page", other), ("book", visit), ("visit", bookID), ("revision", "99"),
                               ("ticket", ""), ("extra", "1"), ("mode", "bitmap"), ("mode", "stroke")] {
            try await choose(current.merging([field: value]) { _, new in new }, accepted: false)
        }
        live.drawingGestureRecognizer.numberOfTouches = 1
        try expect(await eraserState()["eraserTicket"] as? String == "", "held touch offered mode change")
        try await choose(current, accepted: false)
        live.drawingGestureRecognizer.numberOfTouches = 0
        try await choose(current, accepted: false)
        live.zoomScale = 1
        live.contentOffset = .zero
        live.contentSize = live.bounds.size
        let turn = live.gestureRecognizers!.first!
        let touch = UITouch()
        touch.point = CGPoint(x: 250, y: 150)
        let event = UIEvent(allTouches: [touch])
        let beforeTouch = await choice("pixel")
        turn.touchesBegan([touch], with: event)
        let held = await choice("pixel")
        try expect(held["ticket"] == "" && beforeTouch["ticket"] != "", "held finger still offered a mode change")
        try await choose(beforeTouch, accepted: false)
        try await choose(held, accepted: false)
        turn.touchesCancelled([touch], with: event)
        turn.reset()
        try await choose(held, accepted: false)
        let delayed = await choice("pixel")
        live.delegate!.canvasViewDidBeginUsingTool(live)
        try await choose(delayed, accepted: false)
        live.delegate!.canvasViewDidEndUsingTool(live)
        var settling: Message?
        module.later(delayed, reply: ExactReply { settling = $0 })
        try expect(settling?["ok"] as? Bool == false, "mode queued or accepted during settlement")
        await module.drainFixtureQueue()
        try await choose(delayed, accepted: false)
        live.refuseEraser = true
        let rejected = await choice("pixel")
        try await choose(rejected, accepted: false)
        live.refuseEraser = false
        try await choose(rejected, accepted: false)
        try expect((live.tool as? PKEraserTool)?.eraserType == .vector, "refusal changed Stroke")
        let zooming = await choice("pixel")
        live.isZooming = true
        try expect(await eraserState()["eraserTicket"] as? String == "", "zoom offered mode change")
        try await choose(zooming, accepted: false)
        live.isZooming = false
        try await choose(zooming, accepted: false)
        let once = await choice("pixel")
        try await choose(once, accepted: true)
        try await choose(once, accepted: false)
        try set("eraser")
        try expect(canvas === live && (live.tool as? PKEraserTool)?.eraserType == .bitmap,
                   "repeated props lost Pixel or replaced canvas")
        // A raw Pencil contact may precede the tool delegate. A Pen prop
        // must not swap out Pixel before the recognizer releases that touch.
        live.drawingGestureRecognizer.numberOfTouches = 1
        try set("pen")
        try expect((live.tool as? PKEraserTool)?.eraserType == .bitmap, "Pen replaced held Pixel before Begin")
        live.delegate!.canvasViewDidBeginUsingTool(live)
        live.drawingGestureRecognizer.numberOfTouches = 0
        live.delegate!.canvasViewDidEndUsingTool(live)
        await module.drainFixtureQueue()
        try expect(live.tool is PKInkingTool, "Pen did not take over after release")
        live.drawingGestureRecognizer.numberOfTouches = 1
        try set("eraser")
        try expect(live.tool is PKInkingTool, "Pixel replaced held Pen before Begin")
        live.drawingGestureRecognizer.numberOfTouches = 0
        try set("eraser")
        try expect((live.tool as? PKEraserTool)?.eraserType == .bitmap, "idle props did not install Pixel")
        live.refusePen = true
        try set("pen")
        try expect(!live.isUserInteractionEnabled && (live.tool as? PKEraserTool)?.eraserType == .bitmap,
                   "declined Pen left Pixel accepting input")
        await contact(Array(Self.original.dropFirst()))
        try verify(Self.original, revision: 0)
        live.refusePen = false
        try set("eraser")
        try expect(live.isUserInteractionEnabled && live === canvas, "fresh Eraser did not restore the original canvas")
        try await heldHandoff()
        try await choose(choice("stroke"), accepted: true)
        try await choose(once, accepted: false)
        try expect((live.tool as? PKEraserTool)?.eraserType == .vector, "duplicate revived Pixel")
        try writes.check(0)
        print("PASS readback, held Pen and Eraser, stale canvas and layout, duplicate and refused mode, zero page writes")
    }

    func eraserModes(seed: Bool) async throws {
        let index = root.appendingPathComponent("folio-notebook.plist")
        // The previous process used the published pre-mode notebook schema.
        // Inspect it before any writer can decode or backfill it.
        let legacy = seed ? nil : try Data(contentsOf: index)
        if let legacy {
            guard let fields = try PropertyListSerialization.propertyList(from: legacy, format: nil) as? Message,
                  let pen = fields["tool"] as? Message,
                  Set(fields.keys) == ["order", "active", "tool"],
                  Set(pen.keys) == ["color", "width", "custom", "recents"] else {
                throw EraserFailure(message: "expected an older notebook with no eraser setting")
            }
        }
        try await start(seed: seed)
        let before = try Data(contentsOf: index)
        if let legacy { try expect(legacy == before, "opening the older notebook rewrote the index") }
        try set("eraser")
        // Exact validates the entire record. An old caller must never
        // receive new fields, even when an eraser is already installed.
        let plain = await state()
        try expect(plain["eraserMode"] == nil && plain["eraserTicket"] == nil, "changed legacy state shape")
        let current = await eraserState()
        try expect(current["eraserMode"] as? String == "stroke",
                   "Stroke must be confirmed by the mounted eraser before choosing Pixel")
        try expect((canvas.tool as? PKEraserTool)?.eraserType == .vector, "missing vector eraser")
        var thick = Mark("thick", 72, 40, 52)
        thick.box.size.height = 20
        var cut = thick
        cut.notch = CGRect(x: 20, y: 6, width: 12, height: 8)
        let full = Self.original + [thick], partial = Self.original + [cut]
        var lifted = cut
        lifted.box = cut.box.offsetBy(dx: 30, dy: 20)
        let moved = Self.original + [lifted]
        if !seed {
            try verify(moved, revision: 7)
            try expect(current["canUndo"] as? Bool == false, "cold writer inherited history")
            try await choose(choice("pixel"), accepted: true)
            try expect(try Data(contentsOf: index) == before, "mode rewrote older notebook index")
            var edited = lifted
            edited.notch!.size.width += 3
            await contact(Self.original + [edited])
            try verify(Self.original + [edited], revision: 8)
            try await history("undo", moved, revision: 9)
            try set("lasso")
            try await command("select", path: "180,90 310,90 310,150 180,150")
            let writes = try PageWrites(root)
            try await command("copy")
            try writes.check(0)
            let stale = await ticket()
            try await command("paste", id: other, expect: false)
            try verify(moved, revision: 9)
            try await command("paste")
            let duplicate = Marks.translated(lifted, by: CGSize(width: 10, height: 10))
            try verify(moved + [duplicate], revision: 10)
            try await command("cut", captured: stale, expect: false)
            try await command("cut")
            try verify(moved, revision: 11)
            try await command("paste")
            let shifted = Marks.translated(duplicate, by: CGSize(width: 10, height: 10))
            try verify(moved + [shifted], revision: 12)
            try writes.check(3)
            try await history("undo", moved, revision: 13)
            try await history("redo", moved + [shifted], revision: 14)
            print("PASS masked Copy, Cut, two Pastes and history, wrong page and stale ticket refused")
            print("PASS cold writer defaults to Stroke without backfill, retains editable notch, edits again and undoes")
            return
        }

        for pixel in [false, true] {
            let proof = Mounted(root.appendingPathComponent(pixel ? "pixel-handoff" : "stroke-handoff"))
            try await proof.noIdleObservation(pixel: pixel)
        }
        try await Mounted(root.appendingPathComponent("active-handoff")).preserveAdmittedStroke()
        try await Mounted(root.appendingPathComponent("held-mode")).heldModeChange(full, partial)
        try await rejectMaskLoss(cut)
        try await checkModeBoundary()
        try set("pen")
        await contact(full)
        try verify(full, revision: 1)
        try set("eraser")
        await contact(Self.original)
        try verify(Self.original, revision: 2)
        try await history("undo", full, revision: 3)
        let original = try file(page)
        try await choose(choice("pixel"), accepted: true)
        let live = canvas
        live.zoomScale = 1
        live.contentOffset = .zero
        live.contentSize = live.bounds.size
        let back = live.drawing
        let watch = try PageWrites(root)
        PKDrawing.dropMasks = true
        await contact(partial)
        PKDrawing.dropMasks = false
        try verify(full, revision: 3)
        try watch.check(0)
        let rejected = await state()
        try expect(rejected["canRedo"] as? Bool == true && (rejected["error"] as? String)?.isEmpty == false,
                   "lossy Pixel save did not preserve Redo and report refusal")
        print("PASS direct mask loss restored the prior drawing without writes or history changes")
        live.delegate!.canvasViewDidBeginUsingTool(live)
        live.drawing.strokes = partial
        try expect(try file(page) == original, "tentative notch persisted while held")
        live.drawing = back
        live.delegate!.canvasViewDidEndUsingTool(live)
        await module.drainFixtureQueue()
        try expect(try file(page) == original, "contact cancellation changed stored ink")
        await contact(partial)
        try verify(partial, revision: 4)
        let stale = await choice("stroke")
        live.drawing = back
        await module.drainFixtureQueue()
        try verify(full, revision: 3)
        try expect(try file(page) == original, "late restoration did not retract the exact file")
        try expect(await state()["canRedo"] as? Bool == true, "restoration lost Redo")
        let writes = try PageWrites(root)
        await contact(partial, swipe: true)
        try writes.check(1)
        try await choose(stale, accepted: false)
        try expect(await state()["active"] as? String == page, "immediate swipe left unsettled ink")
        try verify(partial, revision: 4)
        try expect(try Data(contentsOf: index) == before, "mode or erase wrote notebook settings")
        print("PASS whole stroke, held and post-End restore with prior Redo, one interior mask save, immediate swipe refused")

        live.zoomScale = 2
        live.contentOffset = CGPoint(x: 10, y: 20)
        let loop = "126,52 246,52 246,108 126,108 126,52", drag = "186,80 246,120"
        try set("lasso")
        try await command("select", path: loop)
        try preview(await ticket(), drag)
        let (fixed, layer) = try layers()
        try expect(fixed.image?.strokes == Self.original && layer.image?.strokes == [cut],
                   "preview lost notch or lifted unselected ink")
        try expect(layer.marks.first?.box.origin == CGPoint(x: 194, y: 100), "wrong zoomed offset")
        try await command("cancel")
        try restored()
        try verify(partial, revision: 4)
        try writes.check(0)
        try await command("select", path: loop)
        let drop = await ticket()
        try preview(drop, drag)
        try await command("move", path: drag, captured: drop)
        try await command("move", path: drag, captured: drop, expect: false)
        try writes.check(1)
        try verify(moved, revision: 5)
        try await history("undo", partial, revision: 6)
        try await history("redo", moved, revision: 7)
        try set("eraser")
        try expect((canvas.tool as? PKEraserTool)?.eraserType == .bitmap, "history changed the active mode")
        print("PASS 2x masked preview, zero writes on cancel, one on drop, exact Undo/Redo and untouched neighbor")

        // Same swipe, same fitted page, now settled. An inert gesture
        // recognizer must not make the preceding negative pass.
        canvas.zoomScale = 1
        canvas.contentOffset = .zero
        canvas.contentSize = canvas.bounds.size
        let oldMode = await choice("stroke")
        swipeLeft()
        await module.drainFixtureQueue()
        let neighbor = await state()
        try expect(neighbor["active"] as? String == other, "valid settled swipe did not reach neighbor")
        visit = neighbor["visit"] as! String
        try set("eraser", page: other)
        try expect(await eraserState()["eraserMode"] as? String == "stroke", "Pixel leaked to adjacent page")
        try expect(try file(other) == originalNeighbor && canvas.drawing.strokes == Self.witness, "changed adjacent ink")
        let returned = await call(scoped(["op": "openPage", "page": page]))
        try expect(returned["ok"] as? Bool == true, "could not return to erased page")
        visit = await state()["visit"] as! String
        try set("eraser")
        try await choose(oldMode, accepted: false)
        try verify(moved, revision: 7)
        print("PASS settled swipe reaches neighbor, returns with the moved notch, stale visit refused")

        let refused = Mounted(root.appendingPathComponent("refused"))
        try await refused.start(seed: true)
        try await refused.refusedPixel(full, partial)
    }

    private func refusedPixel(_ full: [Mark], _ partial: [Mark]) async throws {
        await contact(full)
        try set("eraser")
        try await choose(choice("pixel"), accepted: true)
        let before = try file(page)
        let pages = root.appendingPathComponent("folio-pages"), parked = root.appendingPathComponent("parked")
        try FileManager.default.moveItem(at: pages, to: parked)
        canvas.zoomScale = 1
        canvas.contentOffset = .zero
        canvas.contentSize = canvas.bounds.size
        await contact(partial, swipe: true)
        swipeLeft()
        await module.drainFixtureQueue()
        let failed = await eraserState()
        try expect(failed["dirty"] as? Bool == true && failed["failed"] as? Bool == true &&
                   failed["active"] as? String == page && failed["eraserTicket"] as? String == "" &&
                   canvas.drawing.strokes == partial, "failed Pixel save lost pending ink or admitted departure")
        try FileManager.default.moveItem(at: parked, to: pages)
        try expect(try file(page) == before, "failed save damaged original")
        try expect(try file(other) == originalNeighbor, "failed save damaged neighbor")
        print("PASS failed Pixel save preserved pending notch, blocked turn, original and adjacent files unchanged")
    }
}
