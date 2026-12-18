import Foundation

struct Mark: Codable, Equatable {
    let style: String
    var x: Double
    var y: Double
}

enum Fixture: StrokeArchive {
    static func read(_ bytes: Data) throws -> [Mark] { try JSONDecoder().decode([Mark].self, from: bytes) }
    static func write(_ strokes: [Mark]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(strokes)
    }
    static func bounds(_ mark: Mark) -> CGRect { CGRect(x: mark.x - 1, y: mark.y - 1, width: 2, height: 2) }
    static func translate(_ mark: Mark, by delta: CGSize) -> Mark {
        Mark(style: mark.style, x: mark.x + delta.width, y: mark.y + delta.height)
    }
}

typealias Editor = InkEditor<Fixture>
func check(_ condition: Bool, _ message: String) { precondition(condition, message) }
let box = Editor.Action.select([CGPoint(x: 0, y: 0), CGPoint(x: 20, y: 0),
                                CGPoint(x: 20, y: 20), CGPoint(x: 0, y: 20)])
let shift = CGSize(width: 30, height: 4)

@main
struct Check {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        #if FOLIO_EDIT_REPLAY
        try await sessionChecks(root.appendingPathComponent("session"))
        try await maskSessionCheck(root.appendingPathComponent("mask"))
        #endif
        let (a, b) = try await exercise(PageStore(directory: root), at: root)
        let (moved, neighbor) = try await moveBoundary(PageStore(directory: root), at: root)
        let reopened = try PageStore(directory: root)
        for page in [a, b, moved, neighbor] {
            let disk = try await reopened.load(page.id)
            check(disk.id == page.id && disk.ink == page.ink && disk.revision == page.revision, "reopen")
        }
        print("PASS reopen preserves page IDs, final revisions and archives")
        try await moveRoundTrip(reopened, at: root)
        try await crossPagePasteHistory(reopened, at: root)
        try await lassoGeometry(reopened, at: root)
        try await revisitHistory(reopened, at: root)
        try await precisionChecks(reopened, root: root)
        let other = try PageStore(directory: root.appendingPathComponent("other"))
        _ = try await other.createIfMissing(id: a.id, ink: a.ink)
        let isolatedEditor = Editor(store: reopened)
        do {
            _ = try await isolatedEditor.open(a.id, store: other)
            fatalError("foreign page store")
        } catch InkEditError.stale {}
        print("PASS foreign store with matching page ID refused")
        #if canImport(PencilKit)
        try await checkPencil(reopened)
        #endif
    }

    static func moveBoundary(_ store: isolated PageStore, at root: URL) throws -> (StoredPage, StoredPage) {
        let middle = Mark(style: "green", x: 50, y: 60)
        let seed = [Mark(style: "blue", x: 5, y: 6), middle, Mark(style: "red", x: 12, y: 11)]
        let a = try store.create(ink: Data([32]) + Fixture.write(seed))
        let b = try store.create(ink: Fixture.write([seed[2]]))
        func file(_ page: StoredPage) throws -> Data {
            try Data(contentsOf: root.appendingPathComponent(page.id.uuidString + ".folio-page"))
        }
        let witness = try file(b)
        let editor = Editor(store: store)
        var h = try editor.open(a.id, store: store)

        // Leave both Undo and Redo populated at the interruption boundary.
        h = try editor.apply(box, using: h, store: store)
        h = try editor.apply(.move(CGSize(width: 1, height: 1)), using: h, store: store)
        let first = try store.load(a.id)
        let group = [Mark(style: "blue", x: 6, y: 7), middle, Mark(style: "red", x: 13, y: 12)]
        check(try Fixture.read(first.ink) == group, "first move changed unselected ink")
        h = try editor.apply(box, using: h, store: store)
        h = try editor.apply(.move(shift), using: h, store: store)
        let future = try store.load(a.id)
        h = try editor.apply(.undo, using: h, store: store)
        check(try store.load(a.id).ink == first.ink && future.ink != first.ink, "missing move history")
        let original = try file(a)

        h = try editor.apply(box, using: h, store: store)
        check(editor.selected == [0, 2], "group missing before refusal")
        // This step changes x=6 and y=7 but rounds away at x=13 and y=12.
        // The other axis moving successfully must not mask a split group.
        let tiny = CGFloat(6).ulp
        for partial in [CGSize(width: tiny, height: 0), CGSize(width: tiny, height: 1),
                        CGSize(width: 1, height: -tiny)] {
            do {
                try editor.apply(.move(partial), using: h, store: store)
                fatalError("partially translated lasso committed")
            } catch InkEditError.invalidGeometry {}
            check(try editor.active == h && editor.selected == [0, 2] && file(a) == original,
                  "geometry refusal consumed the drag or wrote ink")
        }

        let canceled = h
        h = try editor.apply(.cancel, using: h, store: store)
        check(editor.selected.isEmpty && h.revision == canceled.revision, "cancel kept or committed drag")
        func rejectLateMove(_ stale: Editor.Handle, _ store: isolated PageStore) throws {
            let live = editor.active, selected = editor.selected
            do {
                try editor.apply(.move(shift), using: stale, store: store)
                fatalError("delayed drag admitted")
            } catch InkEditError.stale {}
            check(try editor.active == live && editor.selected == selected &&
                  file(a) == original && file(b) == witness, "stale move changed ink or selection")
        }
        try rejectLateMove(canceled, store)
        let retired = try editor.apply(box, using: h, store: store)
        h = try editor.open(b.id, store: store)
        h = try editor.apply(box, using: h, store: store)
        check(editor.selected == [0], "missing live neighbor selection")
        try rejectLateMove(retired, store)
        h = try editor.open(a.id, store: store)
        h = try editor.apply(box, using: h, store: store)
        check(h.revision == retired.revision && editor.selected == [0, 2], "same-revision revisit")
        try rejectLateMove(retired, store)

        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        do {
            defer { try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
            try editor.apply(.move(CGSize(width: -2, height: 1)), using: h, store: store)
            fatalError("move should fail without write permission")
        } catch let error as CocoaError where error.code == .fileWriteNoPermission {}
        check(editor.selected.isEmpty, "failed move kept selection")
        try rejectLateMove(h, store)
        h = try editor.apply(.undo, using: editor.active!, store: store)
        check(try store.load(a.id).ink == a.ink, "interruption polluted undo")
        h = try editor.apply(.redo, using: h, store: store)
        check(try store.load(a.id).ink == first.ink, "lost first redo")
        h = try editor.apply(.redo, using: h, store: store)
        check(try store.load(a.id).ink == future.ink, "lost second redo")

        // Both centers can represent this small step. A fixed tolerance would lose it.
        h = try editor.apply(.undo, using: h, store: store)
        h = try editor.apply(box, using: h, store: store)
        let step = CGFloat(13).ulp
        h = try editor.apply(.move(CGSize(width: step, height: -step)), using: h, store: store)
        let moved = try store.load(a.id)
        let expected = [Mark(style: "blue", x: 6 + step, y: 7 - step), middle,
                        Mark(style: "red", x: 13 + step, y: 12 - step)]
        check(try Fixture.read(moved.ink) == expected, "representable group move refused or distorted")
        h = try editor.apply(.redo, using: h, store: store)
        check(h.revision == moved.revision, "new move did not discard old redo")
        h = try editor.apply(.undo, using: h, store: store)
        check(try store.load(a.id).ink == first.ink, "move was not one undo")
        h = try editor.apply(.redo, using: h, store: store)
        let redone = try store.load(a.id)
        check(try redone.ink == moved.ink && redone.revision == h.revision &&
              redone.revision > moved.revision && file(b) == witness, "redo or neighbor changed")
        print("PASS partial, canceled, stale and failed moves preserve history and both pages")
        return (redone, b)
    }

    // A codec can keep the stroke count while losing a selected displacement
    // or changing an unselected mark. Exercise both through the real store.
    static func moveRoundTrip(_ store: isolated PageStore, at root: URL) throws {
        enum Rounded: StrokeArchive {
            static func read(_ bytes: Data) throws -> [Mark] { try Fixture.read(bytes) }
            static func write(_ strokes: [Mark]) throws -> Data {
                var copy = strokes
                for i in copy.indices { copy[i].x.round() }
                return try Fixture.write(copy)
            }
            static func bounds(_ mark: Mark) -> CGRect { Fixture.bounds(mark) }
            static func translate(_ mark: Mark, by delta: CGSize) -> Mark { Fixture.translate(mark, by: delta) }
        }
        let editor = InkEditor<Rounded>(store: store)
        for (blue, middle, dx) in [(5.75, 50.0, 0.25), (5.0, 50.25, 1.0)] {
            let marks = [Mark(style: "blue", x: blue, y: 6), Mark(style: "green", x: middle, y: 60),
                         Mark(style: "red", x: 12, y: 11)]
            let page = try store.create(ink: Fixture.write(marks))
            let file = root.appendingPathComponent(page.id.uuidString + ".folio-page")
            var h = try editor.open(page.id, store: store)
            h = try editor.apply(.select([.zero, CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100),
                                          CGPoint(x: 0, y: 100)]), using: h, store: store)
            h = try editor.apply(.eraseStrokes, using: h, store: store)
            h = try editor.apply(.undo, using: h, store: store)
            guard case .select(let loop) = box else { fatalError("missing lasso") }
            h = try editor.apply(.select(loop), using: h, store: store)
            let original = try Data(contentsOf: file)
            check(editor.selected == [0, 2], "missing selection for rounded archive")
            do {
                try editor.apply(.move(CGSize(width: dx, height: 0)), using: h, store: store)
                fatalError("lossy move committed")
            } catch InkEditError.invalidArchive {}
            check(try Data(contentsOf: file) == original, "lossy move changed file")
            try editor.apply(.redo, using: editor.active!, store: store)
            check(try Fixture.read(store.load(page.id).ink).isEmpty, "lossy move lost redo")
        }
        print("PASS move refuses decoded drift in selected and unselected strokes without losing redo")
    }

    static func crossPagePasteHistory(_ store: isolated PageStore, at root: URL) throws {
        let source = try store.create(ink: Fixture.write([
            Mark(style: "blue", x: 5, y: 6), Mark(style: "green", x: 50, y: 60),
            Mark(style: "red", x: 12, y: 11)
        ]))
        let anchor = Mark(style: "anchor", x: 9, y: 7)
        let destination = try store.create(ink: Data([32]) + Fixture.write([anchor]))
        func file(_ page: StoredPage) throws -> Data {
            try Data(contentsOf: root.appendingPathComponent(page.id.uuidString + ".folio-page"))
        }
        let original = try file(source)
        let editor = Editor(store: store)
        var h = try editor.open(source.id, store: store)
        h = try editor.apply(box, using: h, store: store)
        check(editor.selected == [0, 2], "source lasso")
        let copied = try editor.apply(.copy, using: h, store: store)
        check(try file(source) == original && editor.selected == [0, 2], "copy changed source")

        // Leave a real selection at risk, including on the same-revision return to A.
        func rejectLateErase(_ store: isolated PageStore, _ live: Editor.Handle, _ indices: [Int]) throws {
            let before = try file(destination)
            check(editor.selected == indices, "missing live selection")
            do {
                try editor.apply(.eraseStrokes, using: copied, store: store)
                fatalError("retired source selection erased ink")
            } catch InkEditError.stale {}
            guard try editor.active == live && editor.selected == indices &&
                  file(source) == original && file(destination) == before else {
                fatalError("late erase changed a selection or page")
            }
        }

        h = try editor.open(destination.id, store: store)
        h = try editor.apply(box, using: h, store: store)
        try rejectLateErase(store, h, [0])
        h = try editor.apply(.paste(shift), using: h, store: store)
        let pasted = try store.load(destination.id)
        let expected = [anchor, Mark(style: "blue", x: 35, y: 10), Mark(style: "red", x: 42, y: 15)]
        check(try Fixture.read(pasted.ink) == expected && file(source) == original, "wrong private paste")
        h = try editor.apply(.undo, using: h, store: store)
        let undone = try store.load(destination.id)
        check(try undone.ink == destination.ink && file(source) == original, "cross-page paste undo")
        h = try editor.apply(.redo, using: h, store: store)
        let redone = try store.load(destination.id)
        guard try h.page == destination.id && h.revision == redone.revision &&
              redone.ink == pasted.ink && redone.revision > undone.revision &&
              undone.revision > pasted.revision && file(source) == original else {
            fatalError("cross-page paste redo did not restore exact ink")
        }
        let saved = try file(destination)
        h = try editor.open(source.id, store: store)
        h = try editor.apply(box, using: h, store: store)
        try rejectLateErase(store, h, [0, 2])
        check(try file(destination) == saved, "return to source changed destination")
        print("PASS cross-page paste undo and redo, unchanged source and stale selection refusal on both pages")
    }

    static func lassoGeometry(_ store: isolated PageStore, at root: URL) throws {
        let marks = [Mark(style: "first", x: 12, y: 16), Mark(style: "outside", x: 25, y: 30),
                     Mark(style: "last", x: 4, y: 2)]
        let page = try store.create(ink: Fixture.write(marks))
        let file = root.appendingPathComponent(page.id.uuidString + ".folio-page")
        let original = try Data(contentsOf: file)
        let editor = Editor(store: store)
        var handle = try editor.open(page.id, store: store)
        let a = CGPoint.zero, b = CGPoint(x: 20, y: 0)
        let c = CGPoint(x: 20, y: 20), d = CGPoint(x: 0, y: 20)
        let square = [a, b, c, d]
        let limit: CGFloat = 1_073_741_824
        let collapsed = [[a, b], [a, a, a], [a, b, a, b],
                         [a, CGPoint(x: 1, y: 1), c],
                         [CGPoint(x: -limit, y: limit), a, CGPoint(x: limit, y: -limit)],
                         [a, b, c, b, a], [a, b, c, b, CGPoint(x: 10, y: 0)],
                         square + square]
        handle = try editor.apply(.select(square), using: handle, store: store)
        check(editor.selected == [0, 2], "missing ordered lasso control")
        for path in collapsed {
            for trace in [path, Array(path.reversed())] {
                do {
                    try editor.apply(.select(trace), using: handle, store: store)
                    fatalError("collapsed lasso accepted")
                } catch InkEditError.invalidGeometry {}
                check(editor.active == handle && editor.selected == [0, 2], "collapsed lasso lost selection")
            }
        }

        let tiny = CGFloat.leastNonzeroMagnitude
        let valid: [([CGPoint], [Int])] = [
            ([a, b, b, c, d, a], [0, 2]), // repeated samples
            ([a, c, d, b], [0, 2]), // bow tie, signed area zero
            ([a, b, CGPoint(x: 20, y: 2), CGPoint(x: 0, y: 2)], []), // bottom edge excluded
            (square, [0, 2]),
            ([a, CGPoint(x: tiny, y: 0), CGPoint(x: 0, y: tiny)], []),
            (square, [0, 2]),
            ([CGPoint(x: limit, y: limit), CGPoint(x: limit.nextDown, y: limit),
              CGPoint(x: limit, y: limit.nextDown)], []),
            // These triangles disappear if the products or differences round first.
            ([a, CGPoint(x: limit, y: limit - 1), CGPoint(x: limit - 1, y: limit - 2)], []),
            ([CGPoint(x: -limit, y: -limit), CGPoint(x: limit, y: limit), CGPoint(x: 0, y: tiny)], []),
            ([CGPoint(x: 4, y: 2), CGPoint(x: 5, y: 2), CGPoint(x: 4, y: CGFloat(2).nextUp)], [2])
        ]
        for (path, expected) in valid {
            for trace in [path, Array(path.reversed())] {
                let prior = handle
                handle = try editor.apply(.select(trace), using: prior, store: store)
                check(handle != prior && editor.selected == expected, "valid lasso changed")
            }
        }
        check(try handle.revision == 0 && Data(contentsOf: file) == original, "lasso changed disk")
        print("PASS collapsed lassos retain ordered selection, valid empty and skinny loops still apply")
    }

    // A valid replacement can keep both the page ID and its revision. An old
    // history must not be able to overwrite it through a newly issued handle.
    static func revisitHistory(_ store: isolated PageStore, at root: URL) throws {
        let seed = [Mark(style: "blue", x: 5, y: 6), Mark(style: "green", x: 50, y: 60),
                    Mark(style: "red", x: 12, y: 11)]
        let source = try Data([32]) + Fixture.write(seed)
        let replacement = try Fixture.write([Mark(style: "gold", x: 8, y: 9)])
        let neighbor = try store.create(ink: Fixture.write([seed[1]]))
        let witness = root.appendingPathComponent(neighbor.id.uuidString + ".folio-page")
        let pristine = try Data(contentsOf: witness)
        let editor = Editor(store: store)
        enum Change: CaseIterable { case none, ink, encoding, revision }
        var leaks: [String] = []
        for action in [Editor.Action.undo, .redo] {
            for change in Change.allCases {
                let page = try store.create(ink: source)
                let file = root.appendingPathComponent(page.id.uuidString + ".folio-page")
                var h = try editor.open(page.id, store: store)
                h = try editor.apply(box, using: h, store: store)
                check(editor.selected == [0, 2], "expected a live multi-stroke selection")
                h = try editor.apply(.copy, using: h, store: store)
                h = try editor.apply(.move(shift), using: h, store: store)
                let moved = try store.load(page.id).ink
                h = try editor.apply(.paste(.zero), using: h, store: store)
                let pasted = try store.load(page.id).ink
                let old = try editor.apply(.undo, using: h, store: store)
                check(try store.load(page.id).ink == moved && source != moved && moved != pasted, "history seed")
                _ = try editor.open(neighbor.id, store: store)
                switch change {
                case .ink, .encoding:
                    let bytes = try Data(contentsOf: file)
                    var record = try PropertyListSerialization.propertyList(from: bytes, format: nil) as! [String: Any]
                    record["ink"] = change == .ink ? replacement : Data([32]) + moved
                    try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
                        .write(to: file, options: .atomic)
                    let replaced = try store.load(page.id)
                    check(replaced.revision == old.revision && replaced.ink != moved, "replacement seed")
                case .revision:
                    let save = try store.prepare(page: page.id, ink: moved)
                    check(try store.commit(save) && save.revision != old.revision, "revision control")
                case .none: break
                }
                let before = try Data(contentsOf: file)
                h = try editor.open(page.id, store: store)
                do {
                    try editor.apply(action, using: old, store: store)
                    fatalError("retired history action accepted")
                } catch InkEditError.stale {}
                check(try Data(contentsOf: file) == before && editor.active == h, "stale action changed page")
                let next = try editor.apply(action, using: h, store: store)
                if change == .none {
                    let expected: Data
                    if case .undo = action { expected = source } else { expected = pasted }
                    check(try store.load(page.id).ink == expected && next.revision > h.revision, "lost valid history")
                } else if try Data(contentsOf: file) != before || next.revision != h.revision {
                    leaks.append("\(change)/\(action)")
                }
                check(try Data(contentsOf: witness) == pristine, "revisit changed neighboring page")
            }
        }
        guard leaks.isEmpty else { fatalError("obsolete history replaced ink: \(leaks)") }
        print("PASS exact revisits keep undo and redo, replaced archives reject obsolete history")
    }

    static func exercise(_ store: isolated PageStore, at root: URL) throws -> (StoredPage, StoredPage) {
        let marks = [Mark(style: "blue", x: 5, y: 6), Mark(style: "green", x: 50, y: 60),
                     Mark(style: "red", x: 12, y: 11)]
        // Whitespace ensures an undo that merely re-encodes equivalent ink cannot pass.
        let a = try store.create(ink: Data([32]) + Fixture.write(marks))
        let b = try store.create(ink: Fixture.write([marks[1]]))
        let editor = Editor(store: store)
        var h = try editor.open(a.id, store: store)
        let extreme = [CGPoint(x: -1e200, y: -1e200), CGPoint(x: 1e200, y: 1e200),
                       CGPoint(x: -1e200, y: 1e200)]
        let edge: CGFloat = 1_073_741_824
        let bounded = [CGPoint(x: -edge, y: -edge), CGPoint(x: edge, y: edge),
                       CGPoint(x: -edge, y: edge)]
        let file = root.appendingPathComponent(a.id.uuidString + ".folio-page")
        let pristine = try Data(contentsOf: file)
        for polygon in [bounded, Array(bounded.reversed())] {
            h = try editor.apply(.select(polygon), using: h, store: store)
            check(editor.selected == [0, 1], "winding at world boundary")
        }
        let invalid: [Editor.Action] = [
            .select(extreme), .select(Array(extreme.reversed())),
            .select([.zero, CGPoint(x: edge + 1, y: 0), CGPoint(x: 0, y: 1)]),
            .select([.zero, CGPoint(x: CGFloat.nan, y: 0), CGPoint(x: 0, y: 1)]),
            .move(CGSize(width: edge, height: 0)), .move(CGSize(width: 1e200, height: 0))
        ]
        for action in invalid {
            do {
                try editor.apply(action, using: h, store: store)
                fatalError("unsafe geometry accepted")
            } catch InkEditError.invalidGeometry {}
            check(editor.active == h && editor.selected == [0, 1], "refusal changed selection")
            check(try Data(contentsOf: file) == pristine, "refusal changed stored envelope")
        }
        h = try editor.apply(.undo, using: h, store: store)
        check(h.revision == 0, "geometry refusal polluted undo")
        let malformed = try store.create(ink: Fixture.write([Mark(style: "bad", x: 1e200, y: 0)]))
        do {
            _ = try editor.open(malformed.id, store: store)
            fatalError("invalid stroke bounds accepted")
        } catch InkEditError.invalidGeometry {}
        check(try store.load(malformed.id).ink == malformed.ink, "invalid source changed")
        print("PASS winding-invariant edge selection, overflow refused without selection, history or file changes")

        h = try editor.open(a.id, store: store)
        let alias = editor
        for switchPage in [false, true] {
            let captured = try alias.apply(box, using: h, store: store)
            if switchPage {
                _ = try editor.open(b.id, store: store)
            } else {
                h = try editor.apply(.cancel, using: captured, store: store)
            }
            do {
                try alias.apply(.eraseStrokes, using: captured, store: store)
                fatalError("old reference erased ink")
            } catch InkEditError.stale {}
            check(try Data(contentsOf: file) == pristine, "stale erase changed A")
            check(try store.load(b.id).revision == 0, "stale erase changed B")
            h = try editor.open(a.id, store: store)
        }
        print("PASS retained editor shares invalidation on cancel and switching pages")
        for cancel in [Editor.Action.pan, .cancel, .move(.zero)] {
            let gesture = try editor.apply(box, using: h, store: store)
            h = try editor.apply(cancel, using: gesture, store: store)
            do {
                try editor.apply(.move(shift), using: gesture, store: store)
                fatalError("late drag")
            } catch InkEditError.stale {}
            h = try editor.apply(.move(shift), using: h, store: store)
        }
        check(try store.load(a.id).revision == 0, "cancel wrote")
        check(try store.load(a.id).ink == a.ink, "no-op changed bytes")
        print("PASS pan, cancel, delayed drag, empty selection and zero move write nothing")

        h = try editor.apply(box, using: h, store: store)
        check(editor.selected == [0, 2], "polygon selection")
        h = try editor.apply(.move(shift), using: h, store: store)
        let moved = try store.load(a.id)
        check(moved.revision == 1 && moved.id == a.id, "one transaction")
        check(try Fixture.read(moved.ink) == [Fixture.translate(marks[0], by: shift), marks[1],
                                            Fixture.translate(marks[2], by: shift)], "styles and order")
        h = try editor.apply(.undo, using: h, store: store)
        check(try store.load(a.id).ink == a.ink, "undo original bytes")
        h = try editor.apply(.undo, using: h, store: store)
        check(h.revision == 2, "only one undo")
        h = try editor.apply(.redo, using: h, store: store)
        check(try store.load(a.id).ink == moved.ink, "redo exact bytes")
        h = try editor.apply(.undo, using: h, store: store)
        print("PASS two nonadjacent strokes move together, one exact undo and redo")

        h = try editor.apply(box, using: h, store: store)
        let copied = try editor.apply(.copy, using: h, store: store)
        h = try editor.apply(.paste(shift), using: copied, store: store)
        check(try Fixture.read(store.load(a.id).ink).count == 5, "same-page paste")
        let old = try editor.apply(.undo, using: h, store: store)
        h = try editor.open(b.id, store: store)
        do {
            try editor.apply(.eraseStrokes, using: old, store: store)
            fatalError("cross-page")
        } catch InkEditError.stale {}
        h = try editor.apply(.paste(shift), using: h, store: store)
        let pasted = try store.load(b.id)
        check(try Fixture.read(pasted.ink) == [marks[1], Fixture.translate(marks[0], by: shift),
                                              Fixture.translate(marks[2], by: shift)], "cross-page paste")
        h = try editor.open(a.id, store: store)
        do {
            try editor.apply(.move(shift), using: old, store: store)
            fatalError("A to B to A")
        } catch InkEditError.stale {}
        for action in [Editor.Action.cut, .eraseStrokes] {
            h = try editor.apply(box, using: h, store: store)
            h = try editor.apply(action, using: h, store: store)
            check(try Fixture.read(store.load(a.id).ink) == [marks[1]], "only selected strokes removed")
            h = try editor.apply(.undo, using: h, store: store)
            check(try store.load(a.id).ink == a.ink, "removal undo")
        }
        check(try store.load(b.id).ink == pasted.ink, "A undo affected B")
        h = try editor.open(b.id, store: store)
        h = try editor.apply(.undo, using: h, store: store)
        check(try store.load(b.id).ink == b.ink, "B undo")
        print("PASS private copy, same/cross-page paste, cut, stroke erase, page-local undo and stale handles")

        let fm = FileManager.default
        let previous = try store.load(b.id)
        let all = Editor.Action.select([.zero, CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100)])
        h = try editor.apply(all, using: h, store: store)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        do {
            defer { try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
            try editor.apply(.cut, using: h, store: store)
            fatalError("run without root to exercise real permission failure")
        } catch let error as CocoaError where error.code == .fileWriteNoPermission {}
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        do {
            defer { try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
            try editor.apply(.paste(shift), using: editor.active!, store: store)
            fatalError("paste should fail without write permission")
        } catch let error as CocoaError where error.code == .fileWriteNoPermission {}
        check(try store.load(b.id).revision == previous.revision, "failed cut or paste advanced revision")
        check(try store.load(b.id).ink == previous.ink, "disk rollback")
        h = try editor.apply(.undo, using: editor.active!, store: store)
        check(h.revision == previous.revision, "failed cut polluted undo")
        h = try editor.apply(.paste(shift), using: h, store: store)
        check(try store.load(b.id).ink == pasted.ink, "failed cut replaced clipboard")
        h = try editor.apply(.undo, using: h, store: store)
        check(try store.load(b.id).ink == b.ink, "recovery")
        print("PASS actual cut and paste failure preserves archive, history and clipboard, then recovers")

        h = try editor.open(a.id, store: store)
        h = try editor.apply(box, using: h, store: store)
        let changed = try store.prepare(page: a.id, ink: moved.ink)
        check(try store.commit(changed), "intervening writer")
        do {
            try editor.apply(.move(shift), using: h, store: store)
            fatalError("stale revision")
        } catch InkEditError.stale {}
        check(try store.load(a.id).ink == moved.ink, "overwrote newer ink")
        print("PASS intervening revision refused")

        for action in [Editor.Action.copy, .paste(shift)] {
            let record = try store.create(ink: a.ink)
            h = try editor.open(record.id, store: store)
            h = try editor.apply(box, using: h, store: store)
            let damaged = try store.prepare(page: record.id, ink: Data([0xff]))
            check(try store.commit(damaged), "seed corrupt archive")
            do {
                try editor.apply(action, using: h, store: store)
                fatalError("damaged source or destination")
            } catch InkEditError.stale {}
            do {
                _ = try editor.open(record.id, store: store)
                fatalError("decoded damaged archive")
            } catch is DecodingError {}
            check(try store.load(record.id).ink == Data([0xff]), "rewrote damaged archive")
        }
        print("PASS corrupt source and target refused unchanged")
        return try (store.load(a.id), store.load(b.id))
    }
}

#if canImport(PencilKit)
import PencilKit
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

func checkPencil(_ store: isolated PageStore) throws {
    let points = [CGFloat(5), 10].map { x in
        PKStrokePoint(location: CGPoint(x: x, y: 8), timeOffset: TimeInterval(x / 60),
                      size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: 1)
    }
    let stroke = PKStroke(ink: PKInk(.pen, color: .blue),
                          path: PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 42)))
    let original = PencilArchive.write([stroke])
    let a = try store.create(ink: original)
    let editor = InkEditor<PencilArchive>(store: store)
    var h = try editor.open(a.id, store: store)
    h = try editor.apply(.select([.zero, CGPoint(x: 20, y: 0), CGPoint(x: 20, y: 20),
                                  CGPoint(x: 0, y: 20)]), using: h, store: store)
    h = try editor.apply(.move(shift), using: h, store: store)
    let moved = try PencilArchive.read(store.load(a.id).ink)
    check(moved.count == 1 && moved[0].ink.inkType == .pen, "editable pen")
    let expected = stroke.renderBounds.offsetBy(dx: shift.width, dy: shift.height)
    check(abs(moved[0].renderBounds.midX - expected.midX) < 0.1 &&
          abs(moved[0].renderBounds.midY - expected.midY) < 0.1, "page-space displacement")
    try editor.apply(.undo, using: h, store: store)
    check(try store.load(a.id).ink == original, "PencilKit archive undo")
    print("PASS PencilKit move geometry and original archive undo")
    #if os(iOS)
    h = try editor.open(a.id, store: store)
    let pass = [6, 7, 8, 9, 10].map { CGPoint(x: 7, y: $0) }
    h = try editor.apply(.erasePath(pass, halfWidth: 1), using: h, store: store)
    let after = try store.load(a.id)
    let clipped = try PencilArchive.read(after.ink)
    check(clipped.count == 1, "partial stroke removed")
    guard let mask = clipped[0].mask else { fatalError("missing mask") }
    check(mask.contains(CGPoint(x: 5, y: 8)) && mask.contains(CGPoint(x: 10, y: 8)) &&
          !mask.contains(CGPoint(x: 7, y: 8)), "PencilKit clip samples")
    h = try editor.apply(.undo, using: h, store: store)
    check(try store.load(a.id).ink == original, "original PencilKit bytes")
    try editor.apply(.redo, using: h, store: store)
    check(try store.load(a.id).ink == after.ink, "edited PencilKit bytes")
    print("PASS synthetic PencilKit clip and exact history")
    #endif
}
#endif
