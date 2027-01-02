import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

@main struct ObjectsCheck {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        precondition(
            FileManager.default.fileExists(atPath: root.appendingPathComponent(".synthetic-test").path))
        let store = try BoardStore(root: root)
        let expected = root.appendingPathComponent("expected")
        if CommandLine.arguments.last == "cold" {
            let saved = try PropertyListDecoder().decode(
                [BoardDocument].self, from: Data(contentsOf: expected))
            let a = try await store.load(saved[0].id)
            let b = try await store.load(saved[1].id)
            precondition([a, b] == saved)
            let shelf = try await store.objects()
            precondition(shelf.items.count == 1 && shelf.unavailable == 1)
            let object = shelf.items[0]
            precondition(object.title == "Circuit" && object.marks.count == 2)
            var again = BoardEditor(document: b)
            try again.place(object, at: CGPoint(x: 170, y: 110))
            precondition(again.document.marks.count == b.marks.count + 2)
            let folder = root.appendingPathComponent("folio-boards")
            try FileManager.default.removeItem(
                at: folder.appendingPathComponent(object.id.uuidString + ".folio-object"))
            let missing = try await store.objects()
            let unchanged = try await store.load(b.id)
            precondition(missing.items.isEmpty && unchanged == b)
            print(
                "PASS process reopen, reusable across boards, missing and corrupt files leave placed vectors intact"
            )
            return
        }
        var source = BoardEditor(document: try await store.create(title: "Original"))
        let line = BoardMark(points: [CGPoint(x: -120, y: -10), CGPoint(x: -70, y: -10)], color: .teal)
        let curve = BoardMark(
            points: [CGPoint(x: -70, y: -10), CGPoint(x: -50, y: 0), CGPoint(x: -60, y: 10)], color: .oxide)
        let outside = BoardMark(points: [.zero], color: .ink)
        for mark in [line, curve, outside] { try source.append(mark) }
        let frame = CGRect(x: -132, y: -20, width: 94, height: 48)
        try source.attach(BoardLink(book: UUID(), page: UUID(), region: frame))
        let original = try await store.save(source.document, camera: BoardCamera())
        let object = try BoardObject(capturing: original, in: frame, title: "Circuit")
        precondition(object.marks.count == 2 && object.marks[0].id != line.id)
        precondition((try? BoardObject(capturing: original, in: .zero, title: "Empty")) == nil)
        try await store.saveObject(object)
        do {
            try await store.saveObject(object)
            fatalError("overwrote object")
        } catch BoardFault.stale {}
        let boards = try await store.list()
        precondition(boards.entries.count == 1)
        let folder = root.appendingPathComponent("folio-boards")
        try Data([9]).write(to: folder.appendingPathComponent(UUID().uuidString + ".folio-object"))
        let file = folder.appendingPathComponent(object.id.uuidString + ".folio-object")
        let bytes = try Data(contentsOf: file)
        let sourceURL = folder.appendingPathComponent(original.id.uuidString + ".folio-board")
        let sourceBytes = try Data(contentsOf: sourceURL)
        var plain = BoardEditor(document: BoardDocument(title: "Unlinked"))
        try plain.place(object, at: .zero)
        try plain.document.validate()
        precondition(plain.document.format == 3 && plain.document.cards.isEmpty)
        var dest = BoardEditor(document: try await store.create(title: "Second"))
        try dest.append(outside)
        try dest.attach(original.cards[0])
        let before = dest.document
        let center = CGPoint(x: -150, y: 70)
        _ = object.preview(at: center)
        precondition(dest.document == before)
        do {
            try dest.place(object, at: CGPoint(x: 32768, y: 0))
            fatalError("out of bounds")
        } catch {}
        precondition(dest.document == before)
        try dest.place(object, at: center)
        let one = dest.document
        dest.undo()
        precondition(dest.document == before)
        dest.redo()
        precondition(dest.document == one)
        try dest.place(object, at: CGPoint(x: 60, y: -45))
        let two = dest.document
        let a = two.marks[1]
        let b = two.marks[3]
        precondition(
            (try? BoardObject(capturing: two, in: a.bounds.insetBy(dx: -2, dy: -2), title: "Partial")) == nil)
        precondition(two.marks.count == 5 && Set(two.marks.map(\.id)).count == 5)
        precondition(a.group != nil && a.group != b.group && a.group == two.marks[2].group)
        dest.undo()
        precondition(dest.document == one)
        dest.redo()
        precondition(dest.document == two)
        let delta = CGPoint(x: 20, y: 30)
        dest.beginMove(a.id)
        dest.previewMove(delta)
        dest.cancel()
        precondition(dest.document == two)
        dest.beginMove(a.id)
        dest.previewMove(delta)
        try dest.finishMove()
        let moved = dest.document
        precondition(
            moved.marks[1] == a.translated(by: delta) && moved.marks[2] == two.marks[2].translated(by: delta))
        precondition(moved.marks[3...] == two.marks[3...])
        let point = moved.marks[1].points[0]
        let adjusted = BoardPrecision(mode: .adjust).preview(
            [point, CGPoint(x: point.x, y: point.y - 15)], color: .ink, scale: 1, marks: moved.marks)!
        try dest.applyStroke(adjusted)
        precondition(adjusted.id == a.id && adjusted.group == a.group && adjusted.color == a.color)
        precondition(dest.document.marks[2...] == moved.marks[2...])
        dest.undo()
        precondition(dest.document == moved)
        dest.redo()
        let saved = try await store.save(dest.document, camera: BoardCamera())
        let untouched = try await store.load(original.id)
        let after = try Data(contentsOf: file)
        let afterSource = try Data(contentsOf: sourceURL)
        precondition(afterSource == sourceBytes)
        precondition(
            saved.cards == before.cards && saved.marks[0] == outside && untouched == original
                && bytes == after)
        try PropertyListEncoder().encode([original, saved]).write(to: expected)
        print(
            "PASS explicit save, preview cancel, atomic placement, independent IDs, grouped move, endpoint edit, undo/redo, link and source isolation"
        )
    }
}
