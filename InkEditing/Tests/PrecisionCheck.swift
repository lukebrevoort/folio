import Foundation

private struct Sample: Codable, Equatable {
    let point: CGPoint
    let width: Double
    let pressure: Double
    let time: Double
}

private struct Line: Codable, Equatable {
    let color: String
    let samples: [Sample]
    let bounds: CGRect
    var mask: [CGRect]?
    var transformed = false

    func visible(_ point: CGPoint) -> Bool {
        (mask ?? [bounds]).contains { $0.contains(point) }
    }
}

private enum Lines: StrokeArchive {
    static func read(_ bytes: Data) throws -> [Line] { try JSONDecoder().decode([Line].self, from: bytes) }
    static func write(_ strokes: [Line]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var encoded = strokes
        for i in encoded.indices where encoded[i].color == "lossy" { encoded[i].mask = nil }
        return try encoder.encode(encoded)
    }
    static func preservesClip(_ expected: Line, _ decoded: Line) -> Bool { expected == decoded }
    static func bounds(_ stroke: Line) -> CGRect { stroke.bounds }
    static func translate(_ stroke: Line, by delta: CGSize) -> Line { fatalError("unexpected translation") }
    static func clip(_ stroke: Line, keeping pieces: [CGRect]) throws -> Line? {
        guard stroke.mask == nil, !stroke.transformed else { throw InkEditError.refused }
        guard !pieces.isEmpty else { return nil }
        var result = stroke
        result.mask = pieces
        return result
    }
}

private func line(_ y: CGFloat, _ color: String) -> Line {
    Line(color: color, samples: [
        Sample(point: CGPoint(x: 0, y: y), width: 2, pressure: 0.25, time: 0),
        Sample(point: CGPoint(x: 50, y: y), width: 4, pressure: 0.8, time: 0.5),
        Sample(point: CGPoint(x: 100, y: y), width: 3, pressure: 0.35, time: 1)
    ], bounds: CGRect(x: -2, y: y - 2, width: 104, height: 4))
}

func precisionChecks(_ store: isolated PageStore, root: URL) throws {
    try tangentChecks(store, root: root)
    typealias Editor = InkEditor<Lines>
    let editor = Editor(store: store)
    let trail = [CGPoint(x: 4, y: 4), CGPoint(x: 6, y: 5), CGPoint(x: 6, y: 5),
                 CGPoint(x: 8, y: 7), CGPoint(x: 6, y: 9), CGPoint(x: 4, y: 9)]
    for path in [trail, Array(trail.reversed())] {
        var brush = try PrecisionEraser(points: path, halfWidth: 2)
        let pieces = try brush.remaining(in: CGRect(x: 0, y: 0, width: 12, height: 12))!
        for i in 0..<48 {
            for j in 0..<48 {
                let p = CGPoint(x: CGFloat(i) / 4 + 0.125, y: CGFloat(j) / 4 + 0.125)
                let erased = trail.contains { abs($0.x - p.x) < 2 && abs($0.y - p.y) < 2 }
                check(pieces.filter { $0.contains(p) }.count == (erased ? 0 : 1), "2D clip mismatch")
            }
        }
    }
    var full = try PrecisionEraser(points: [.zero], halfWidth: 2)
    let covered = try full.remaining(in: CGRect(x: -1, y: -1, width: 2, height: 2))
    check(covered == [], "full coverage must differ from a miss")
    var bounded = try PrecisionEraser(points: (0..<128).map { CGPoint(x: $0, y: 0) }, halfWidth: 1)
    let far = CGRect(x: 500, y: 500, width: 1, height: 1)
    for _ in 0..<512 { _ = try bounded.remaining(in: far) }
    do {
        _ = try bounded.remaining(in: far)
        fatalError("ignored gesture work limit")
    } catch InkEditError.invalidGeometry {}
    print("PASS 4608 independent area probes across overlapping dabs, repeated samples and reversal")
    let original = [line(-20, "red"), line(0, "blue"), line(20, "green")]
    let a = try store.create(ink: Data([32]) + Lines.write(original))
    let b = try store.create(ink: Lines.write([original[1]]))
    let points = [-4, -2, 0, 2, 4].map { CGPoint(x: 50, y: $0) }
    let swipe = Editor.Action.erasePath(points, halfWidth: 2)
    var h = try editor.open(a.id, store: store)
    let old = h
    h = try editor.apply(.cancel, using: h, store: store)
    do {
        try editor.apply(swipe, using: old, store: store)
        fatalError("late eraser")
    } catch InkEditError.stale {}
    _ = try editor.open(b.id, store: store)
    do {
        try editor.apply(swipe, using: h, store: store)
        fatalError("wrong page")
    } catch InkEditError.stale {}
    check(try store.load(b.id).ink == b.ink, "wrong page changed")
    h = try editor.open(a.id, store: store)
    let noisy = (0..<129).map { CGPoint(x: 50 + $0 % 2, y: 0) }
    let invalid: [Editor.Action] = [
        .erasePath(noisy, halfWidth: 2), .erasePath([], halfWidth: 2),
        .erasePath([.zero, CGPoint(x: 99, y: 1)], halfWidth: 2),
        .erasePath([CGPoint(x: CGFloat.infinity, y: 0)], halfWidth: 1),
        .erasePath([CGPoint(x: 1e200, y: 1)], halfWidth: 1),
        .erasePath([CGPoint(x: 1_073_741_824, y: 1)], halfWidth: 1),
        .erasePath(points, halfWidth: .nan), .erasePath(points, halfWidth: 0),
        .erasePath(points, halfWidth: 33)
    ]
    for action in invalid {
        do {
            try editor.apply(action, using: h, store: store)
            fatalError("invalid eraser")
        } catch InkEditError.invalidGeometry {}
        check(editor.active == h, "invalid eraser consumed handle")
    }
    for y in [4, 10] {
        h = try editor.apply(.erasePath([CGPoint(x: 50, y: y)], halfWidth: 2), using: h, store: store)
    }
    h = try editor.apply(.undo, using: h, store: store)
    check(h.revision == 0, "refusal, tangent or miss wrote ink")
    check(try store.load(a.id).ink == a.ink, "refusal changed bytes")
    print("PASS eraser cancellation, stale/wrong page, nine invalid paths, tangent and miss")

    h = try editor.apply(swipe, using: h, store: store)
    let edited = try store.load(a.id)
    let result = try Lines.read(edited.ink)
    check(result.count == 3 && edited.revision == 1, "one transaction")
    check(result[0] == original[0] && result[2] == original[2], "unaffected strokes")
    check(result[1].samples == original[1].samples && result[1].color == original[1].color, "metadata")
    for i in 0..<400 {
        let x = CGFloat(i) / 4 + 0.125
        check(result[1].visible(CGPoint(x: x, y: 0)) == (x < 48 || x > 52), "only contacted centerline")
    }
    h = try editor.apply(.undo, using: h, store: store)
    check(try store.load(a.id).ink == a.ink, "exact original")
    h = try editor.apply(.undo, using: h, store: store)
    check(h.revision == 2, "extra undo")
    h = try editor.apply(.redo, using: h, store: store)
    check(try store.load(a.id).ink == edited.ink, "exact edited archive")
    print("PASS 400 centerline probes, stroke order, color, width, pressure, time, exact undo and redo")

    for masked in [true, false] {
        var unsupported = original[1]
        if masked { unsupported.mask = [unsupported.bounds] } else { unsupported.transformed = true }
        let record = try store.create(ink: Lines.write([original[1], unsupported]))
        h = try editor.open(record.id, store: store)
        do {
            try editor.apply(swipe, using: h, store: store)
            fatalError("flattened unsupported stroke")
        } catch InkEditError.refused {}
        let current = try store.load(record.id)
        check(current.ink == record.ink && current.revision == 0, "partial edit")
    }
    print("PASS mask and transform refusal on second hit preserves entire page")

    let lossy = try store.create(ink: Lines.write([line(0, "lossy")]))
    h = try editor.open(lossy.id, store: store)
    do {
        try editor.apply(.erasePath([CGPoint(x: 2, y: 0)], halfWidth: 32), using: h, store: store)
        fatalError("lossy re-encoding")
    } catch InkEditError.invalidArchive {}
    check(try store.load(lossy.id).ink == lossy.ink, "mask loss reached disk")
    print("PASS dropped mask rejected before commit")
    h = try editor.open(b.id, store: store)
    let fm = FileManager.default
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
    do {
        defer { try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        try editor.apply(swipe, using: h, store: store)
        fatalError("expected write failure")
    } catch let error as CocoaError where error.code == .fileWriteNoPermission {}
    h = try editor.apply(.undo, using: editor.active!, store: store)
    check(h.revision == 0, "failed erase added undo")
    check(try store.load(b.id).ink == b.ink, "failed erase changed bytes")
    print("PASS write refusal preserves original archive and history")
}

private func tangentChecks(_ store: isolated PageStore, root: URL) throws {
    typealias Editor = InkEditor<Lines>
    let editor = Editor(store: store)
    let r: CGFloat = 0.7
    var cases = 0
    for base: CGFloat in [10, -14, 0.25, -4.25, 1_000_000_000, -1_000_000_004, -49.2, 45.2] {
        for vertical in [false, true] {
            for low in [true, false] {
                // Swap axes and reflect the approach, including across negative coordinates.
                func point(_ axis: CGFloat, _ along: CGFloat = 0) -> CGPoint {
                    vertical ? CGPoint(x: along, y: axis) : CGPoint(x: axis, y: along)
                }
                let rect = CGRect(origin: point(base, -4), size: vertical
                    ? CGSize(width: 8, height: 4) : CGSize(width: 4, height: 8))
                let edge = low ? base : base + 4
                // Independently rounded decimal inputs can disagree in both frames.
                let center: CGFloat
                if low && base == -49.2 { center = -49.9 }
                else if !low && base == 45.2 { center = 49.9 }
                else { center = low ? edge - r : edge + r }
                let samples = [-2, 2].map { Sample(point: point(base + 2, CGFloat($0)), width: 4,
                                                   pressure: 0.4, time: Double($0 + 2)) }
                let stroke = Line(color: "blue", samples: samples, bounds: rect)
                let page = try store.create(ink: Data([32]) + Lines.write([stroke]))
                let url = root.appendingPathComponent(page.id.uuidString + ".folio-page")
                let before = try Data(contentsOf: url)
                var h = try editor.open(page.id, store: store)
                h = try editor.apply(.erasePath([point(center)], halfWidth: r), using: h, store: store)
                let unchanged = try Data(contentsOf: url) == before
                let tangentRevision = h.revision
                // Sixteen local spacings are tiny at page scale and still resolvable at board scale.
                let depth = 16 * max(edge.ulp, center.ulp, r.ulp)
                let inward = low ? center + depth : center - depth
                do {
                    h = try editor.apply(.erasePath([point(inward)], halfWidth: r), using: h, store: store)
                } catch InkEditError.refused {
                    fatalError("tangent at \(center) changed file=\(!unchanged), revision=\(tangentRevision), blocked real erase")
                }
                check(unchanged && tangentRevision == 0, "decimal tangent changed archive")
                let edited = try store.load(page.id)
                let result = try Lines.read(edited.ink)
                check(edited.revision == 1 && result.count == 1 && result[0].samples == samples, "shallow edit")
                check(!result[0].visible(point(low ? edge + depth / 2 : edge - depth / 2)), "lost real overlap")
                check(result[0].visible(point(low ? edge + depth * 2 : edge - depth * 2)), "oversized cut")
                h = try editor.apply(.undo, using: h, store: store)
                check(try store.load(page.id).ink == page.ink, "decimal undo")
                h = try editor.apply(.undo, using: h, store: store)
                check(h.revision == 2, "decimal tangent added undo")
                try editor.apply(.redo, using: h, store: store)
                check(try store.load(page.id).ink == edited.ink, "decimal redo")
                cases += 1
            }
        }
    }
    print("PASS \(cases) four-sided decimal tangencies followed by shallow edits, undo and redo")
}

#if FOLIO_EDIT_REPLAY
@MainActor
func maskSessionCheck(_ root: URL) async throws {
    typealias Session = EditingSession<Lines>
    let target = line(0, "blue")
    let neighbor = line(8, "green")
    let bytes = try Lines.write([target, neighbor])
    let blank = try Lines.write([])
    let pageID: UUID
    let clipped: Data

    // Release each exclusive owner before resuming from disk.
    do {
        let (owner, first) = try await Session.resume(directory: root, blank: bytes)
        pageID = first.ticket.page
        let erase = Session.Editor.Action.erasePath([CGPoint(x: 50, y: 0)], halfWidth: 1)
        guard case .accepted(let edit) = await owner.send(.tool(erase), using: first.ticket),
              case .refused(let blocked) = await owner.send(.tool(erase), using: edit.ticket),
              case .accepted(let undo) = await owner.send(.tool(.undo), using: blocked.ticket),
              case .accepted(let redo) = await owner.send(.tool(.redo), using: undo.ticket)
        else { fatalError("precision ingress") }
        clipped = edit.page.archive
        check(blocked.page.revision == 1 && blocked.page.archive == clipped &&
              undo.page.archive == bytes && redo.page.archive == clipped &&
              redo.page.revision == 3, "precision session history")
        print("PASS session precision mask, repeat refusal and exact undo/redo")
    }

    do {
        let (owner, reopened) = try await Session.resume(directory: root, blank: blank)
        check(reopened.ticket.page == pageID && reopened.page.revision == 3 &&
              reopened.page.archive == clipped, "precision redo lost on reopen")
        let strokes = try Lines.read(reopened.page.archive)
        guard let cut = strokes.first, cut.mask?.count == 4 else { fatalError("missing precision mask") }
        var unmasked = cut
        unmasked.mask = nil
        check(unmasked == target && strokes == [cut, neighbor], "changed samples, style or neighbor")
        check(target.samples.map { cut.visible($0.point) } == [true, false, true], "wrong erased sample")

        let path = [CGPoint(x: -3, y: -3), CGPoint(x: 103, y: -3),
                    CGPoint(x: 103, y: 3), CGPoint(x: -3, y: 3)]
        guard case .accepted(let lasso) = await owner.send(.tool(.select(path)), using: reopened.ticket),
              lasso.selected == [0],
              case .accepted(let erased) = await owner.send(.tool(.eraseStrokes), using: lasso.ticket),
              case .accepted(let undo) = await owner.send(.tool(.undo), using: erased.ticket)
        else { fatalError("reopened masked stroke is not editable") }
        check(try erased.page.archive == Lines.write([neighbor]), "whole erase changed neighbor")
        check(undo.page.archive == clipped, "undo lost precision mask")
    }
    let (_, saved) = try await Session.resume(directory: root, blank: blank)
    check(saved.ticket.page == pageID && saved.page.revision == 5 &&
          saved.page.archive == clipped, "undo of whole erase lost on reopen")
    print("PASS precision mask and samples survive reopen, lasso erase, undo and second reopen")
}
#endif
