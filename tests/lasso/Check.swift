import Foundation

private typealias Lasso = InkLasso<Marks>
private final class Canvas {}
private struct Failure: Error { let description: String }
private func check(_ condition: Bool, _ description: String) throws {
    if !condition { throw Failure(description: description) }
}

@MainActor
private struct Session {
    let root: URL
    let book: InkNotebook
    let canvas = Canvas()
    let lasso: Lasso
    let view: LassoViewport
    var page: UUID { book.active! }
    var frame: Lasso.Frame { lasso.frame(in: book, canvas: canvas, viewport: view)! }
    var snapshot: InkPages.Snapshot { book.pages.snapshot(for: page)! }

    init(_ root: URL, _ initial: [Mark],
         view: LassoViewport = LassoViewport(offset: CGPoint(x: 10, y: 20),
                                             size: CGSize(width: 400, height: 300), scale: 2)) async throws {
        self.view = view
        self.root = root
        let book = try InkNotebook(directory: root)
        try await book.resume(blank: Marks.write(initial))
        _ = try await book.pages.open(book.active!)
        self.book = book
        lasso = Lasso(notebook: book)
    }

    func file(_ id: UUID) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("folio-pages/\(id.uuidString).folio-page"))
    }

    func verify(_ expected: [Mark], revision: UInt64) throws {
        let record = try PropertyListDecoder().decode(StoredPage.self, from: file(page))
        try check(record.id == page && record.revision == revision, "wrong stored identity or revision")
        try check(record.ink == snapshot.archive && !snapshot.pending, "disk and memory diverged")
        try check(try Marks.read(record.ink) == expected && snapshot.revision == revision,
                  "unexpected geometry, order, style or revision")
    }

    func send(_ action: Lasso.Action, _ path: String = "", writes: Int = 0) async throws {
        let captured = frame.ticket
        var count = 0
        let request = ["op": "lasso", "action": action.rawValue, "page": page.uuidString,
                       "ticket": captured, "path": path]
        try await lasso.handle(request, in: book, canvas: canvas, viewport: view) { edit, bytes in
            count += 1
            try check(edit.pageID == page && snapshot.archive == bytes && snapshot.pending, "unstaged edit")
            try check(lasso.frame(in: book, canvas: canvas, viewport: view) == nil, "input during save")
            try check(try await book.pages.persist(edit), "edit did not save")
            try check(try await !book.pages.persist(edit), "duplicate edit saved twice")
        }
        try check(count == writes && captured != frame.ticket, "wrong save count or replayable ticket")
    }

    func refuse(_ action: Lasso.Action, _ path: String, ticket: String, error: LassoError,
                id: UUID? = nil, owner: InkNotebook? = nil, surface: Canvas? = nil,
                viewport: LassoViewport? = nil) async throws {
        let before = snapshot
        let disk = try file(page)
        do {
            let request = ["op": "lasso", "action": action.rawValue, "page": (id ?? page).uuidString,
                           "ticket": ticket, "path": path]
            try await lasso.handle(request, in: owner ?? book, canvas: surface ?? canvas,
                                   viewport: viewport ?? view) { _, _ in
                throw Failure(description: "refused command reached writer")
            }
            throw Failure(description: "accepted invalid \(action) expecting \(error)")
        } catch let failure as LassoError {
            try check(failure == error, "wrong refusal \(failure)")
        }
        try check(try file(page) == disk && before.archive == snapshot.archive &&
                  before.canUndo == snapshot.canUndo && before.canRedo == snapshot.canRedo &&
                  before.revision == snapshot.revision && !snapshot.pending, "refusal mutated ink or history")
    }
}

@main @MainActor
private enum Check {
    // Long crossing stroke has its center outside. The selected marks are
    // non-contiguous in drawing order. Neighbor is a real separate page.
    static let original = [Mark("blue", 18, 24), Mark("cross", 14, 30, 100),
                           Mark("red", 30, 34), Mark("outside", 140, 85)]
    static let moved = [Mark("blue", 38, 34), original[1], Mark("red", 50, 44), original[3]]
    static let pasted = moved + [Mark("blue", 48, 44), Mark("red", 60, 54)]
    static let witness = [Mark("witness", 80, 110)]
    static let loop = "20,20 70,20 70,65 20,65 20,20"
    static let drag = "30,32 70,52"

    static func history(_ s: Session, redo: Bool, expected: [Mark], revision: UInt64) async throws {
        let pages = s.book.pages
        let step = redo ? pages.redo(on: s.page) : pages.undo(on: s.page)
        guard let edit = step else { throw Failure(description: "missing history entry") }
        try check(try await pages.persist(edit), "history did not save")
        try s.verify(expected, revision: revision)
        try check(s.frame.count == 0, "selection survived history replacement")
    }

    static func write(_ root: URL) async throws {
        let s = try await Session(root, original)
        let a = s.page
        try await s.book.create(blank: Marks.write(witness))
        let b = s.page
        let neighbor = try s.file(b)
        try s.book.select(a)
        try s.verify(original, revision: 0)
        let first = s.frame.ticket
        try check(first == s.frame.ticket && !s.frame.canPaste, "unstable initial frame")
        try await s.refuse(.paste, "", ticket: first, error: .unavailable)
        try await s.send(.select, loop)
        let selected = s.frame
        try check(selected.count == 2 && selected.bounds == CGRect(x: 18, y: 20, width: 48, height: 44),
                  "loop or zoom normalization selected the wrong strokes")
        let request = ["op": "lasso", "action": "move", "page": a.uuidString,
                       "path": drag, "ticket": selected.ticket]
        var state = s.book.state(saving: false, canvasMounted: true, visibleStrokeCount: 4)
        try check(JSONSerialization.isValidJSONObject(state), "invalid initial writer state")
        state["selection"] = selected.reply
        try check(JSONSerialization.isValidJSONObject(state), "selection frame is not a JSON reply")
        try check(JSONSerialization.isValidJSONObject(Lasso.Frame.unavailable.reply), "invalid inactive frame")
        try check(selected.reply["ticket"] as? String == selected.ticket &&
                  Lasso.Frame.unavailable.ticket.isEmpty, "missing selection receipt")
        for key in request.keys {
            var partial = request
            partial[key] = nil
            do {
                try await s.lasso.handle(partial, in: s.book, canvas: s.canvas, viewport: s.view) { _, _ in
                    throw Failure(description: "partial request reached writer")
                }
                throw Failure(description: "missing request field was accepted")
            } catch LassoError.unavailable {}
        }
        try await s.refuse(.move, drag, ticket: first, error: .stale)
        try await s.refuse(.move, drag, ticket: selected.ticket, error: .stale, id: b)
        try await s.refuse(.move, drag, ticket: selected.ticket, error: .stale, surface: Canvas())
        let resized = LassoViewport(offset: .zero, size: s.view.size, scale: 1)
        try await s.refuse(.move, drag, ticket: selected.ticket, error: .stale, viewport: resized)
        let second = try await Session(root.appendingPathComponent("other"), original)
        try await s.refuse(.copy, "", ticket: selected.ticket, error: .stale, owner: second.book)
        try second.verify(original, revision: 0)
        try check(s.frame.ticket == selected.ticket && !s.frame.canPaste, "stale event consumed current selection")
        try s.book.select(b)
        try s.book.select(a)
        try await s.refuse(.move, drag, ticket: selected.ticket, error: .stale)
        try check(s.frame.ticket != selected.ticket && s.frame.count == 0, "prior visit was revived")
        try await s.send(.select, loop)
        try await s.refuse(.move, "180,100 190,120", ticket: s.frame.ticket, error: .invalidPath)
        try await s.refuse(.move, "30,32 395,298", ticket: s.frame.ticket, error: .invalidPath)
        try await s.send(.cancel)
        try await s.refuse(.copy, "", ticket: s.frame.ticket, error: .unavailable)
        try check(!s.snapshot.canUndo && !s.frame.canPaste, "cancel created history or copied ink")
        try s.verify(original, revision: 0)
        print("PASS A1 → B → A2, remount, transform, notebook, cancel and off-paper refusals")

        try await s.send(.select, loop)
        let oldMove = s.frame.ticket
        try await s.send(.move, drag, writes: 1)
        try s.verify(moved, revision: 1)
        try await s.refuse(.move, drag, ticket: oldMove, error: .stale)
        try await s.send(.copy)
        try s.verify(moved, revision: 1)
        try check(s.frame.canPaste && s.frame.count == 2, "copy lost selection")
        let oldPaste = s.frame.ticket
        try await s.send(.paste, writes: 1)
        try s.verify(pasted, revision: 2)
        try await s.refuse(.paste, "", ticket: oldPaste, error: .stale)
        try check(s.frame.bounds.origin == CGPoint(x: 78, y: 60), "wrong pasted selection")
        try await history(s, redo: false, expected: moved, revision: 3)
        try await history(s, redo: false, expected: original, revision: 4)
        try check(!s.snapshot.canUndo && s.snapshot.canRedo, "Undo did not restore original history")
        try await s.send(.select, loop)
        try await s.send(.cancel)
        try check(s.snapshot.canRedo, "cancel cleared Redo")
        try await history(s, redo: true, expected: moved, revision: 5)
        try await history(s, redo: true, expected: pasted, revision: 6)
        try check(try s.file(b) == neighbor && !s.snapshot.canRedo, "changed neighbor or duplicate history")
        try neighbor.write(to: root.appendingPathComponent("neighbor.before"))
        print("PASS select 2/4 → move → copy → paste → Undo ×2 → Redo ×2. Stored 6 strokes at revision 6")
    }

    static func reopen(_ root: URL) async throws {
        let s = try await Session(root, [])
        let other = try PropertyListDecoder().decode(StoredPage.self, from:
            Data(contentsOf: root.appendingPathComponent("neighbor.before")))
        try s.verify(pasted, revision: 6)
        try check(!s.frame.canPaste && s.frame.count == 0 && !s.snapshot.canUndo, "ephemeral state persisted")
        // The earlier red center (94,72) lies in the new group's bounding
        // box. This concave path excludes it while enclosing (90,72) and (114,92).
        try await s.send(.select, "84,68 92,68 92,76 120,84 120,98 106,98 84,76 84,68")
        try check(s.frame.count == 2, "pasted strokes not selectable after reopen")
        try await s.send(.move, "90,70 104,74", writes: 1)
        try s.verify(moved + [Mark("blue", 55, 46), Mark("red", 67, 56)], revision: 7)
        try await history(s, redo: false, expected: pasted, revision: 8)
        try check(try s.file(other.id) == Data(contentsOf: root.appendingPathComponent("neighbor.before")),
                  "neighbor changed across processes")
        print("PASS separate-process reopen → reselect pasted strokes → move → Undo. Neighbor byte-identical")
    }

    static func resize(_ root: URL) async throws {
        for zoom: CGFloat in [1, 2.5, 3.75] {
            let view = LassoViewport(offset: .zero, size: CGSize(width: 320, height: 400), scale: zoom)
            let s = try await Session(root.appendingPathComponent(String(Double(zoom))), original, view: view)
            let x = 34 * zoom + 8, y = 38 * zoom + 8
            let endX = x + 16 * zoom, endY = y + 14 * zoom
            let loop = "0,0 \(40*zoom),0 \(40*zoom),\(42*zoom) 0,\(42*zoom)"
            try await s.send(.select, loop)
            let start = "br:\(x),\(y)"
            try await s.refuse(.move, "\(start) 0,0", ticket: s.frame.ticket, error: .invalidPath)
            try await s.send(.move, "\(start) \(endX),\(endY)", writes: 1)
            var expected = original
            expected[0].box = CGRect(x: 18, y: 24, width: 8, height: 8)
            expected[2].box = CGRect(x: 42, y: 44, width: 8, height: 8)
            try s.verify(expected, revision: 1)
            try await history(s, redo: false, expected: original, revision: 2)
            try await history(s, redo: true, expected: expected, revision: 3)
        }
        print("PASS anchored resize at 1x, 2.5x and 3.75x, inverted scale refused")
    }

    static func fractionalZoom(_ root: URL) async throws {
        let view = LassoViewport(offset: .zero, size: CGSize(width: 400, height: 300), scale: 1.5)
        let s = try await Session(root, original, view: view)
        let page = s.page
        try await s.book.create(blank: Marks.write(witness))
        let other = s.page
        let neighbor = try s.file(other)
        try s.book.select(page)
        let move = "30,39 60,54"
        try await s.send(.select, loop)
        try check(s.frame.count == 2, "fractional zoom selection")
        try await s.send(.copy)
        try await s.send(.move, move, writes: 1)
        try await history(s, redo: false, expected: original, revision: 2)
        try await s.send(.select, loop)
        let selected = s.frame
        try check(selected.count == 2 && selected.canPaste && s.snapshot.canRedo, "missing setup state")

        // Dividing these collinear samples by 1.5 creates a tiny triangle in paper space.
        // An error banner resizes the canvas and retires even a preserved selection.
        // Consume the validated trace without an error, a write or a history step.
        let before = try s.file(page)
        try await s.send(.select, "200,220 210,230 220,240 200,220 200,220")
        try s.verify(original, revision: 2)
        try check(try s.file(page) == before && s.snapshot.canRedo, "retraced line changed bytes or Redo")
        let kept = s.frame
        let drag = s.lasso.drag("\(kept.ticket)/\(move)", in: s.book, canvas: s.canvas, viewport: view)
        try check(kept.ticket != selected.ticket && kept.canPaste && kept.bounds == selected.bounds &&
                  drag?.indices == [0, 2],
                  "collapsed loop lost the selection, changed its order or kept a stale ticket")
        try await s.refuse(.move, move, ticket: selected.ticket, error: .stale)
        // A genuinely thin empty loop must still clear the selection.
        try await s.send(.select, "200,220 210,230 220,240.0000000001 200,220")
        try check(s.frame.count == 0 && s.frame.canPaste, "thin empty loop or clipboard changed")
        try await history(s, redo: true, expected: moved, revision: 3)
        try await s.send(.paste, writes: 1)
        let shift = 20 / view.scale
        try s.verify(moved + [Mark("blue", 18 + shift, 24 + shift), Mark("red", 30 + shift, 34 + shift)], revision: 4)
        try check(try s.file(other) == neighbor, "fractional selection changed neighbor")
        print("PASS fractional zoom preserves selection order, clipboard, Redo and neighbor after a collapsed loop")
    }

    static func edges(_ root: URL) async throws {
        let s = try await Session(root, original)
        try await s.send(.select, loop)
        let prior = s.frame.ticket
        let selected = s.frame, before = try s.file(s.page)
        for path in ["0,0 0,0 0,0", "0,0 10,10 20,20", "20,20 30,30 25,25 20,20"] {
            try await s.send(.select, path)
            try check(try s.file(s.page) == before && s.frame.count == 2 && s.frame.bounds == selected.bounds &&
                      !s.snapshot.canUndo && !s.snapshot.canRedo, "collapsed loop changed selection or history")
        }
        for path in ["nan,0 10,20 30,40", "-1,0 40,1 1,3", "10,10", "10,10 20,20", "11,13  3,4",
                     "0,0 10,10 401,401", "0,0 10,10 nan,nan",
                     String(repeating: "1,1 ", count: 1024) + "0,0"] {
            try await s.refuse(.select, path, ticket: s.frame.ticket, error: .invalidPath)
            try check(s.frame.count == 2, "invalid loop changed selection")
        }
        try await s.refuse(.move, drag, ticket: prior, error: .stale)
        try await s.send(.select, "190,190 195,195 200,190")
        try check(s.frame.count == 0, "valid empty loop did not clear selection")
        try await s.send(.select, "30,32 54,32 54,53 30,53")
        try check(s.frame.count == 1, "half-open boundary changed")
        let stale = s.frame.ticket
        s.lasso.retire()
        try await s.refuse(.move, drag, ticket: stale, error: .stale)
        let marks = [Mark("small", 6, 7), Mark("large", 13, 7)]
        let small = try await Session(root.appendingPathComponent("small"), marks)
        let v = LassoViewport(offset: .zero, size: small.view.size, scale: 1)
        let tool = small.lasso
        func currentTicket() -> String { tool.frame(in: small.book, canvas: small.canvas, viewport: v)!.ticket }
        try await tool.perform(.select, path: "0,0 20,0 20,20 0,20", ticket: currentTicket(), page: small.page,
                               in: small.book, canvas: small.canvas, viewport: v) { _, _ in
            throw Failure(description: "selection edit")
        }
        try check(tool.frame(in: small.book, canvas: small.canvas, viewport: v)?.count == 2, "tiny move setup")
        let beforeHistory = currentTicket()
        let extra = marks + [Mark("later", 60, 50)]
        let pages = small.book.pages
        let change = pages.replace(try Marks.write(extra), on: small.page)!
        try check(try await pages.persist(change), "extra mark did not save")
        try check(try await pages.persist(pages.undo(on: small.page)!), "could not seed Redo")
        // Same page, canvas, visit and bytes. Only the revision changed.
        try await small.refuse(.move, "0,7 5,7", ticket: beforeHistory, error: .stale, viewport: v)
        try await tool.perform(.select, path: "0,0 20,0 20,20 0,20", ticket: currentTicket(), page: small.page,
                               in: small.book, canvas: small.canvas, viewport: v) { _, _ in
            throw Failure(description: "reselection changed history")
        }
        try await small.refuse(.move, "0,7 8.881784197001252e-16,7", ticket: currentTicket(),
                               error: .invalidPath, viewport: v)
        try small.verify(marks, revision: 2)
        try await history(small, redo: true, expected: extra, revision: 3)
        print("PASS invalid/collapsed/empty loops, edge ownership and #116 partial rounding refusal")
    }

    static func transfer(_ root: URL) async throws {
        let s = try await Session(root, original)
        let a = s.page
        let before = try s.file(a)
        try await s.send(.select, loop)
        try await s.send(.copy)
        let source = s.frame.ticket
        try await s.book.create(blank: Marks.write(witness))
        try await s.refuse(.paste, "", ticket: source, error: .stale)
        try check(s.frame.count == 0 && s.frame.canPaste, "copy did not survive page change")
        let result = witness + [Mark("blue", 28, 34), Mark("red", 40, 44)]
        try await s.send(.paste, writes: 1)
        try s.verify(result, revision: 1)
        try await history(s, redo: false, expected: witness, revision: 2)
        try await history(s, redo: true, expected: result, revision: 3)
        try check(try s.file(a) == before, "paste altered source")
        print("PASS explicit paste into a second page and local Undo/Redo. Source byte-identical")
    }

    static func cut(_ root: URL) async throws {
        // A word with separate stem, crossbar and dot, in stroke order.
        let word = [Mark("stem", 18, 24), Mark("crossbar", 16, 26, 10),
                    Mark("body", 27, 28), Mark("dot", 27, 22)]
        let s = try await Session(root, word)
        try await s.send(.select, loop)
        try check(s.frame.count == word.count, "incomplete word")
        let originalBytes = try s.file(s.page)
        let ticket = s.frame.ticket
        // A committed save can outlive its reply. It must never become
        // an unpasteable deletion, even with no strokes left on the page.
        struct LostReply: Error {}
        do {
            try await s.lasso.perform(.cut, ticket: ticket, page: s.page, in: s.book,
                                      canvas: s.canvas, viewport: s.view) { edit, _ in
                try check(try await s.book.pages.persist(edit), "Cut did not commit")
                throw LostReply()
            }
            throw Failure(description: "lost reply reported success")
        } catch is LostReply {}
        try s.verify([], revision: 1)
        try check(s.frame.canPaste && s.frame.count == 0, "lost clipboard after commit")
        try await s.refuse(.cut, "", ticket: ticket, error: .stale)
        try await s.send(.paste, writes: 1)
        let pasted = word.map { Marks.translated($0, by: CGSize(width: 10, height: 10)) }
        try s.verify(pasted, revision: 2)
        try await history(s, redo: false, expected: [], revision: 3)
        try await history(s, redo: false, expected: word, revision: 4)
        let prior = try PropertyListDecoder().decode(StoredPage.self, from: originalBytes)
        try check(s.snapshot.archive == prior.ink && !s.snapshot.canUndo, "Undo did not restore the exact original")
        try await history(s, redo: true, expected: [], revision: 5)
        try await history(s, redo: true, expected: pasted, revision: 6)

        // Select a line wider than this viewport by its center. A refusal
        // must keep both the selected line and the previously copied word.
        let wide = Mark("wide", 12, 70, 230)
        try await s.book.create(blank: Marks.write([wide]))
        try await s.send(.select, "220,105 270,105 270,140 220,140")
        try await s.refuse(.cut, "", ticket: s.frame.ticket, error: .invalidPath)
        try check(s.frame.count == 1 && s.frame.canPaste && !s.snapshot.canUndo, "rejected Cut replaced state")
        try await s.send(.cancel)
        try await s.send(.paste, writes: 1)
        try s.verify([wide] + pasted, revision: 1)
        print("PASS whole word Cut, missing reply after commit, exact Undo/Redo and refused oversized Cut preserved clipboard")
    }

    static func pasteSpacing(_ root: URL) async throws {
        let pair = [Mark("blue", 60, 90, 80), Mark("blue", 60, 110, 80)]
        for kind in ["room", "occupied", "edge", "depart"] {
            let viewport = LassoViewport(offset: .zero, size: CGSize(width: 320, height: kind == "edge" ? 140 : 500), scale: 1)
            let marks = kind == "occupied" ? pair + [Mark("other", 100, 147)] : pair
            let s = try await Session(root.appendingPathComponent(kind), marks, view: viewport)
            try await s.send(.select, "40,70 164,70 164,136 40,136 40,70")
            try await s.send(.copy)
            let ticket = s.frame.ticket
            try check(!s.frame.pasted, "copy showed a paste")
            if kind == "depart" {
                try await s.lasso.perform(.paste, ticket: ticket, page: s.page, in: s.book,
                                          canvas: s.canvas, viewport: viewport) { edit, _ in
                    s.lasso.retire()
                    try check(try await s.book.pages.persist(edit), "lost paste during retirement")
                }
                try check(!s.frame.pasted && s.frame.count == 0, "departure revived paste feedback")
            } else {
                try await s.send(.paste, writes: 1)
                try await s.refuse(.paste, "", ticket: ticket, error: .stale)
                try check(s.frame.pasted && s.frame.count == 2, "paste lost its selection")
                try await s.send(.copy)
                try check(!s.frame.pasted, "stale paste feedback")
            }
            let dy: CGFloat = kind == "room" || kind == "depart" ? 36 : 20
            try s.verify(marks + pair.map { Marks.translated($0, by: CGSize(width: 20, height: dy)) }, revision: 1)
        }
        print("PASS paste clearance, occupied and edge fallback, stale ticket and departure")
    }

    static func interrupted(_ root: URL) async throws {
        let s = try await Session(root, original)
        try await s.send(.select, loop)
        let page = s.page
        let prior = s.frame.ticket
        try await s.lasso.perform(.move, path: drag, ticket: prior, page: page, in: s.book,
                                  canvas: s.canvas, viewport: s.view) { edit, _ in
            s.lasso.retire()
            try check(try await s.book.pages.persist(edit), "lost accepted edit")
        }
        try s.verify(moved, revision: 1)
        try check(s.frame.count == 0, "departure during save revived prior selection")
        try await s.refuse(.move, drag, ticket: prior, error: .stale)
        let stolen = s.frame.ticket
        try await history(s, redo: false, expected: original, revision: 2)
        try await s.refuse(.select, loop, ticket: stolen, error: .stale)

        // Make only this disposable notebook's backing directory unavailable.
        let before = try s.file(page)
        let folder = root.appendingPathComponent("folio-pages")
        let unavailable = root.appendingPathComponent("unavailable")
        try await s.send(.select, loop)
        let ticket = s.frame.ticket
        try FileManager.default.moveItem(at: folder, to: unavailable)
        var refused = false
        do {
            try await s.lasso.perform(.move, path: drag, ticket: ticket, page: page, in: s.book,
                                      canvas: s.canvas, viewport: s.view) { edit, _ in
                do { try check(try await s.book.pages.persist(edit), "superseded") }
                catch { refused = true; throw error }
            }
            throw Failure(description: "write failure reported success")
        } catch where refused {}
        try check(refused && s.snapshot.pending && s.snapshot.revision == 2 &&
                  s.lasso.frame(in: s.book, canvas: s.canvas, viewport: s.view) == nil, "new input on pending save")
        try check(try Data(contentsOf: unavailable.appendingPathComponent("\(page.uuidString).folio-page")) == before,
                  "refused save damaged prior file")
        print("PASS retirement during save, stale revision and real unavailable-directory refusal")
    }

    static func main() async {
        do {
            let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            if CommandLine.arguments[1] == "reopen" {
                try await reopen(root)
            } else {
                try await write(root)
                try await resize(root.appendingPathComponent("resize"))
                try await fractionalZoom(root.appendingPathComponent("fractional"))
                try await edges(root.appendingPathComponent("edges"))
                try await transfer(root.appendingPathComponent("transfer"))
                try await cut(root.appendingPathComponent("cut"))
                try await pasteSpacing(root.appendingPathComponent("spacing"))
                try await interrupted(root.appendingPathComponent("depart"))
            }
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }
}
