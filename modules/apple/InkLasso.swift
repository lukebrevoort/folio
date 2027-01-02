import Foundation

// The writer owns the notebook, the mounted canvas, the save queue and both history
// stacks. A lasso owns only the current selection and a private, notebook-local copy.
protocol LassoArchive {
    associatedtype Stroke
    static func read(_ data: Data) throws -> [Stroke]
    static func write(_ strokes: [Stroke]) throws -> Data
    static func bounds(_ stroke: Stroke) -> CGRect
    static func hasMask(_ stroke: Stroke) -> Bool
    static func sameMask(_ lhs: Stroke, _ rhs: Stroke) -> Bool
    static func scaled(_ stroke: Stroke, around anchor: CGPoint, factor: CGFloat) -> Stroke
    static func translated(_ stroke: Stroke, by delta: CGSize) -> Stroke
}

enum LassoError: Error { case stale, invalidPath, invalidArchive, unavailable }

struct LassoViewport: Equatable {
    // Position of the visible top-left corner in scaled drawing coordinates.
    let offset: CGPoint
    let size: CGSize
    let scale: CGFloat

    var valid: Bool {
        guard scale.isFinite, scale > 0, size.width > 0, size.height > 0,
              [offset.x, offset.y, size.width, size.height].allSatisfy({ $0.isFinite }) else { return false }
        // The scaled world, including the offset, must still fit a finite Exact reply.
        return (scale * 2_147_483_648 + max(abs(offset.x), abs(offset.y))).isFinite
    }

    func point(_ p: CGPoint) throws -> CGPoint {
        guard valid, p.x >= 0, p.x <= size.width, p.y >= 0, p.y <= size.height else {
            throw LassoError.invalidPath
        }
        let result = CGPoint(x: (p.x + offset.x) / scale, y: (p.y + offset.y) / scale)
        guard LassoGeometry.valid(result) else { throw LassoError.invalidPath }
        return result
    }

    func screen(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * scale - offset.x, y: r.minY * scale - offset.y,
               width: r.width * scale, height: r.height * scale)
    }
}

@MainActor
final class InkLasso<Archive: LassoArchive> {
    struct Frame {
        let ticket: String
        let count: Int
        let bounds: CGRect
        let canPaste: Bool
        let pasted: Bool

        static var unavailable: Frame { Frame(ticket: "", count: 0, bounds: .zero, canPaste: false, pasted: false) }

        var reply: [String: Any] {
            ["ticket": ticket, "count": count, "canPaste": canPaste, "pasted": pasted,
             "left": Double(bounds.minX), "top": Double(bounds.minY),
             "right": Double(bounds.maxX), "bottom": Double(bounds.maxY)]
        }
    }

    enum Action: String { case select, move, copy, cut, paste, cancel }

    private struct Target {
        let page: UUID
        let visit: UUID
        let revision: UInt64
        let archive: Data
        let viewport: LassoViewport
        var ticket = UUID().uuidString
    }

    private weak var owner: InkNotebook?
    private weak var surface: AnyObject?
    private var target: Target?
    private var indices = [Int]()
    private var box = CGRect.null
    private var clipboard = [Archive.Stroke]()
    private var saving = false
    private var pasted = false

    init(notebook: InkNotebook) { owner = notebook }

    // Call on loss of tool, paper, view or contact ownership. Release the entire
    // instance on notebook close. Copy is private and survives a page change.
    func retire() {
        surface = nil
        target = nil
        indices = []
        box = .null
        pasted = false
    }

    private func current(_ book: InkNotebook, _ canvas: AnyObject, _ viewport: LassoViewport) -> Bool {
        guard let t = target, owner === book, surface === canvas, t.viewport == viewport,
              book.active == t.page, book.paperSession == t.visit, book.pages.pendingPageIDs.isEmpty,
              let p = book.pages.snapshot(for: t.page) else { return false }
        return p.revision == t.revision && p.archive == t.archive
    }

    // Only the current mounted writer may request a frame. Re-reading a frame
    // during a gesture must not rotate its ticket.
    func frame(in book: InkNotebook, canvas: AnyObject, viewport: LassoViewport) -> Frame? {
        guard !saving, owner === book else { return nil }
        if !current(book, canvas, viewport) {
            retire()
            guard viewport.valid, let id = book.active, book.contains(id),
                  let p = book.pages.snapshot(for: id), book.pages.pendingPageIDs.isEmpty else { return nil }
            surface = canvas
            target = Target(page: id, visit: book.paperSession, revision: p.revision,
                            archive: p.archive, viewport: viewport)
        }
        guard let t = target else { return nil }
        return Frame(ticket: t.ticket, count: indices.count,
                     bounds: indices.isEmpty ? .zero : viewport.screen(box).insetBy(dx: -8, dy: -8),
                     canPaste: !clipboard.isEmpty, pasted: pasted)
    }

    // A read-only projection of the current selection. Never rotate a ticket,
    // stage an archive or touch history while the pointer is down.
    struct Drag {
        let ticket: String
        let indices: [Int]
        let bounds: CGRect
        let offset: CGSize
        var factor: CGFloat = 1
        var anchor: CGPoint = .zero
    }

    func drag(_ sample: String, in book: InkNotebook, canvas: AnyObject, viewport: LassoViewport) -> Drag? {
        let fields = sample.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard !saving, let t = target, fields.count == 2, fields[0] == t.ticket,
              current(book, canvas, viewport) else { return nil }
        let path = String(fields[1])
        if path.contains(":") { return try? resize(path, viewport, ticket: t.ticket) }
        guard let delta = try? moveDelta(path, viewport), delta != .zero else { return nil }
        let rect = viewport.screen(box)
        guard rect.width <= viewport.size.width, rect.height <= viewport.size.height else { return nil }
        return Drag(ticket: t.ticket, indices: indices, bounds: box,
                    offset: CGSize(width: delta.width * viewport.scale, height: delta.height * viewport.scale))
    }

    // Corner names refer to the padded screen frame. Scale the actual ink
    // about its opposite corner, independent of where the finger hit the handle.
    private func resize(_ path: String, _ view: LassoViewport, ticket: String) throws -> Drag {
        let parts = path.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, ["tl", "tr", "bl", "br"].contains(String(parts[0])),
              !indices.isEmpty else { throw LassoError.invalidPath }
        let pair = try LassoGeometry.parse(String(parts[1]), view).paper
        let left = parts[0].last == "l", top = parts[0].first == "t"
        let anchor = CGPoint(x: left ? box.maxX : box.minX, y: top ? box.maxY : box.minY)
        let x = left ? -box.width : box.width, y = top ? -box.height : box.height
        let length = x*x + y*y
        guard pair.count == 2, length > 0,
              abs((pair[0].x - anchor.x - x) * view.scale - (left ? -8 : 8)) <= 14,
              abs((pair[0].y - anchor.y - y) * view.scale - (top ? -8 : 8)) <= 14 else {
            throw LassoError.invalidPath
        }
        let factor = 1 + ((pair[1].x - pair[0].x)*x + (pair[1].y - pair[0].y)*y) / length
        let target = CGRect(x: anchor.x + min(0, factor*x), y: anchor.y + min(0, factor*y),
                            width: box.width * factor, height: box.height * factor)
        guard factor.isFinite, (0.1...8).contains(factor), factor != 1,
              LassoGeometry.valid(target), CGRect(origin: .zero, size: view.size).contains(view.screen(target))
        else { throw LassoError.invalidPath }
        return Drag(ticket: ticket, indices: indices, bounds: box, offset: .zero,
                    factor: factor, anchor: anchor)
    }

    private func moveDelta(_ path: String, _ viewport: LassoViewport) throws -> CGSize {
        let pair = try LassoGeometry.parse(path, viewport).paper
        guard pair.count == 2, !indices.isEmpty,
              box.insetBy(dx: -8 / viewport.scale, dy: -8 / viewport.scale).contains(pair[0]) else {
            throw LassoError.invalidPath
        }
        return CGSize(width: pair[1].x - pair[0].x, height: pair[1].y - pair[0].y)
    }

    // Decode the exact native.later envelope, including the originally captured
    // page. A missing field must never fall back to the active selection.
    func handle(_ request: [String: Any], in book: InkNotebook, canvas: AnyObject,
                viewport: LassoViewport,
                save: @MainActor (InkPages.Edit, Data) async throws -> Void) async throws {
        guard request["op"] as? String == "lasso",
              let name = request["action"] as? String, let action = Action(rawValue: name),
              let id = request["page"] as? String, let page = UUID(uuidString: id),
              let ticket = request["ticket"] as? String, !ticket.isEmpty,
              let path = request["path"] as? String,
              action == .select || action == .move || path.isEmpty else { throw LassoError.unavailable }
        try await perform(action, path: path, ticket: ticket, page: page, in: book,
                          canvas: canvas, viewport: viewport, save: save)
    }

    // The command is captured at pointer-down or button-down, never retargeted
    // on delivery. The existing serialized writer renders and persists the one
    // staged edit. It must throw on refusal and keep failed ink pending.
    func perform(_ action: Action, path: String = "", ticket: String, page: UUID,
                 in book: InkNotebook, canvas: AnyObject, viewport: LassoViewport,
                 save: @MainActor (InkPages.Edit, Data) async throws -> Void) async throws {
        guard !saving, let t = target, t.ticket == ticket, page == t.page,
              current(book, canvas, viewport) else { throw LassoError.stale }
        target?.ticket = UUID().uuidString
        pasted = false
        if action == .cancel { setSelection([], in: []); return }
        var strokes = try Archive.read(t.archive)
        try Self.validate(strokes)
        guard indices.allSatisfy(strokes.indices.contains) else { throw LassoError.invalidArchive }
        var selection = indices
        var cutGroup: [Archive.Stroke]?

        switch action {
        case .select:
            let (polygon, enclosesOnScreen) = try LassoGeometry.parse(path, viewport)
            guard polygon.count >= 3 else { throw LassoError.invalidPath }
            // A retraced gesture consumed its ticket but selected nothing new.
            // Reporting an error would resize the paper and retire the prior selection.
            guard enclosesOnScreen else { return }
            guard LassoGeometry.hasInterior(polygon) else { throw LassoError.invalidPath }
            let hits = strokes.indices.filter { i in
                let r = Archive.bounds(strokes[i])
                return LassoGeometry.contains(CGPoint(x: r.midX, y: r.midY), polygon: polygon)
            }
            setSelection(hits, in: strokes)
            return
        case .copy:
            guard path.isEmpty, !indices.isEmpty else { throw LassoError.unavailable }
            clipboard = indices.map { strokes[$0] }
            return
        case .cut:
            guard path.isEmpty, !indices.isEmpty else { throw LassoError.unavailable }
            let screen = viewport.screen(box)
            guard screen.width <= viewport.size.width, screen.height <= viewport.size.height else {
                throw LassoError.invalidPath
            }
            let group = indices.map { strokes[$0] }
            _ = try Self.roundTrip(group)
            cutGroup = group
            let removed = Set(indices)
            strokes = strokes.indices.compactMap { removed.contains($0) ? nil : strokes[$0] }
            selection = []
        case .move where path.contains(":"):
            let transform = try resize(path, viewport, ticket: ticket)
            for i in indices {
                let result = Archive.scaled(strokes[i], around: transform.anchor, factor: transform.factor)
                let bounds = Archive.bounds(result)
                guard Archive.sameMask(strokes[i], result), LassoGeometry.valid(bounds),
                      CGRect(origin: .zero, size: viewport.size).contains(viewport.screen(bounds))
                else { throw LassoError.invalidArchive }
                strokes[i] = result
            }
        case .move:
            let delta = try moveDelta(path, viewport)
            guard delta != .zero else { return }
            for i in indices { strokes[i] = try Self.moved(strokes[i], delta, viewport) }
        case .paste:
            guard path.isEmpty, !clipboard.isEmpty else { throw LassoError.unavailable }
            let delta = try pasteOffset(viewport, strokes)
            let start = strokes.count
            strokes += try clipboard.map { try Self.moved($0, delta, viewport) }
            selection = Array(start..<strokes.count)
        case .cancel: return
        }

        let (bytes, decoded) = try Self.roundTrip(strokes)
        guard bytes != t.archive else { throw LassoError.invalidArchive }
        // No await separates the live target check from staging the edit.
        guard current(book, canvas, viewport),
              let edit = book.pages.replace(bytes, on: page) else { throw LassoError.stale }
        // A failed save leaves the staged removal pending. Keep the original
        // strokes available for Paste even if the writer has to retry.
        if let cutGroup { clipboard = cutGroup }
        let generation = target?.ticket
        saving = true
        defer { saving = false }
        do { try await save(edit, bytes) }
        catch { retire(); throw error }

        // A save can finish after the owner changes. Keep the committed edit
        // but never re-establish a selection on another surface or visit.
        guard let p = book.pages.snapshot(for: page), !p.pending, p.archive == bytes,
              p.revision > t.revision else { retire(); throw LassoError.stale }
        guard target?.ticket == generation, surface === canvas,
              book.active == page, book.paperSession == t.visit else { retire(); return }
        target = Target(page: page, visit: t.visit, revision: p.revision, archive: bytes, viewport: viewport)
        setSelection(selection, in: decoded)
        pasted = action == .paste
    }

    private func setSelection(_ selected: [Int], in strokes: [Archive.Stroke]) {
        indices = selected
        box = selected.reduce(.null) { $0.union(Archive.bounds(strokes[$1])) }
    }

    private func pasteOffset(_ viewport: LassoViewport, _ strokes: [Archive.Stroke]) throws -> CGSize {
        let source = clipboard.reduce(CGRect.null) { $0.union(Archive.bounds($1)) }
        let anchor = box.isNull ? source : box
        let screen = viewport.screen(source)
        guard screen.width <= viewport.size.width, screen.height <= viewport.size.height else {
            throw LassoError.invalidPath
        }
        // A second Paste steps away from the last copy within the paper.
        let start = viewport.screen(anchor)
        func place(_ x: CGFloat, _ maximum: CGFloat) -> CGFloat {
            min(maximum, max(0, x + 20 <= maximum ? x + 20 : x - 20))
        }
        let x = place(start.minX, viewport.size.width - screen.width)
        let y = place(start.minY, viewport.size.height - screen.height)
        let usual = CGSize(width: (x - screen.minX) / viewport.scale, height: (y - screen.minY) / viewport.scale)

        // Prefer the familiar diagonal. Only step past the selection if the
        // diagonal would obscure most of two strokes' rendered bounds. Bound
        // pair comparisons for large drawings, and never search the page.
        guard !indices.isEmpty, indices.count <= 4096 / clipboard.count else { return usual }
        let nextY = y >= start.minY ? start.maxY + 12 : start.minY - screen.height - 12
        let candidate = CGRect(origin: CGPoint(x: x, y: nextY), size: screen.size)
        guard abs(nextY - start.minY) <= 60,
              CGRect(origin: .zero, size: viewport.size).contains(candidate) else { return usual }
        let selected = indices.map { Archive.bounds(strokes[$0]) }
        let collision = clipboard.contains { stroke in
            let placed = Archive.bounds(stroke).offsetBy(dx: usual.width, dy: usual.height)
            return selected.contains { prior in
                let overlap = placed.intersection(prior)
                return !overlap.isNull && overlap.width * overlap.height * 2 >
                    max(placed.width * placed.height, prior.width * prior.height)
            }
        }
        guard collision, !strokes.contains(where: { viewport.screen(Archive.bounds($0)).intersects(candidate) })
        else { return usual }
        return CGSize(width: usual.width, height: (nextY - screen.minY) / viewport.scale)
    }

    // A canvas save bypasses the Lasso round trip. Decode masked ink before
    // staging it, even if losing a new hole would yield the previous bytes.
    static func masksSurvive(_ strokes: [Archive.Stroke], in bytes: Data) -> Bool {
        guard strokes.contains(where: Archive.hasMask) else { return true }
        guard let decoded = try? Archive.read(bytes), decoded.count == strokes.count else { return false }
        return strokes.indices.allSatisfy { Archive.sameMask(strokes[$0], decoded[$0]) }
    }

    private static func roundTrip(_ strokes: [Archive.Stroke]) throws -> (Data, [Archive.Stroke]) {
        let bytes = try Archive.write(strokes)
        let decoded = try Archive.read(bytes)
        try validate(decoded)
        guard decoded.count == strokes.count,
              strokes.indices.allSatisfy({
                  Archive.bounds(strokes[$0]) == Archive.bounds(decoded[$0]) &&
                  Archive.sameMask(strokes[$0], decoded[$0])
              }) else {
            throw LassoError.invalidArchive
        }
        return (bytes, decoded)
    }

    private static func validate(_ strokes: [Archive.Stroke]) throws {
        for stroke in strokes where !LassoGeometry.valid(Archive.bounds(stroke)) {
            throw LassoError.invalidArchive
        }
    }

    private static func moved(_ stroke: Archive.Stroke, _ delta: CGSize,
                              _ viewport: LassoViewport) throws -> Archive.Stroke {
        let before = Archive.bounds(stroke)
        guard LassoGeometry.valid(CGPoint(x: delta.width, y: delta.height)),
              LassoGeometry.valid(before.offsetBy(dx: delta.width, dy: delta.height)) else {
            throw LassoError.invalidPath
        }
        let result = Archive.translated(stroke, by: delta)
        guard Archive.sameMask(stroke, result) else { throw LassoError.invalidArchive }
        let after = Archive.bounds(result)
        // Match #116. Reject the full group if any requested axis rounds away.
        guard LassoGeometry.valid(after), delta.width == 0 || after.minX != before.minX,
              delta.height == 0 || after.minY != before.minY,
              CGRect(origin: .zero, size: viewport.size).contains(viewport.screen(after)) else {
            throw LassoError.invalidPath
        }
        return result
    }
}

#if canImport(PencilKit)
import PencilKit
#if canImport(UIKit)
import UIKit
#endif

// Preserve PencilKit's editable paths, styles, masks and ordering. Selection is
// computed from rendered bounds, never a flattened image or a second canvas.
enum PencilLassoArchive: LassoArchive {
    static func read(_ data: Data) throws -> [PKStroke] {
        if data.isEmpty { return [] }
        return try PKDrawing(data: data).strokes
    }

    static func write(_ strokes: [PKStroke]) -> Data {
        PKDrawing(strokes: strokes).dataRepresentation()
    }

    static func bounds(_ stroke: PKStroke) -> CGRect { stroke.renderBounds }

    static func hasMask(_ stroke: PKStroke) -> Bool { stroke.mask != nil }

    // A Pixel pass can leave the outer bounds unchanged. PencilKit's mask
    // is in pre-transform coordinates, so moving ink must not move the mask
    // within its stroke or fill an interior hole on archive round-trip.
    static func sameMask(_ lhs: PKStroke, _ rhs: PKStroke) -> Bool {
        guard let a = lhs.mask else { return rhs.mask == nil }
        guard let b = rhs.mask else { return false }
        #if canImport(UIKit)
        guard a.usesEvenOddFillRule == b.usesEvenOddFillRule else { return false }
        #endif
        return a.cgPath == b.cgPath
    }

    static func scaled(_ stroke: PKStroke, around anchor: CGPoint, factor: CGFloat) -> PKStroke {
        var result = stroke
        let scale = CGAffineTransform(a: factor, b: 0, c: 0, d: factor,
                                      tx: anchor.x * (1 - factor), ty: anchor.y * (1 - factor))
        result.transform = stroke.transform.concatenating(scale)
        return result
    }

    static func translated(_ stroke: PKStroke, by delta: CGSize) -> PKStroke {
        var result = stroke
        result.transform = stroke.transform.concatenating(
            CGAffineTransform(translationX: delta.width, y: delta.height))
        return result
    }
}

typealias PencilLasso = InkLasso<PencilLassoArchive>
#endif
