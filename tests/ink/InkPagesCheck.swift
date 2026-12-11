import Foundation

#if canImport(PencilKit)
import AppKit
import PencilKit
#endif

enum InkCheckFailure: Error {
    case assertion(String)
}

func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw InkCheckFailure.assertion(message) }
}

@main
struct InkPagesCheck {
    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("folio-pages")
        let archived = try await exercise(directory)
        let reopened = try InkPages(directory: directory)
        let ids = try await reopened.list()
        try require(Set(ids) == [archived.a, archived.b], "page identities survive reopen")
        let a = try await reopened.open(archived.a)
        let b = try await reopened.open(archived.b)
        try require(a.revision == 5 && a.archive == archived.ink && !a.pending, "reopen A's newest edit")
        try require(b.revision == 1 && b.archive == Data([9]) && !b.pending, "reopen B's independent edit")
        #if canImport(PencilKit)
        let drawing = try PKDrawing(data: a.archive)
        try require(drawing.strokes.count == 2, "reopen both editable strokes")
        try require(drawing.strokes.map(\.ink.inkType) == [.pen, .marker], "reopen each ink type")
        try require(drawing.strokes.map { $0.path.first?.size.width } == [3, 7], "reopen each stroke width")
        try require(drawing.strokes[0].ink.color != drawing.strokes[1].ink.color, "reopen distinct stroke colors")
        print("PASS PencilKit archive preserves editable strokes and their styles")
        #endif
        print("PASS local reopen preserves both page identities, revisions, and archives")
        try await checkNotebook(at: root.appendingPathComponent("notebook"))
    }

    @MainActor
    static func checkNotebook(at directory: URL) async throws {
        let first: UUID
        let second: UUID
        do {
            let notebook = try InkNotebook(directory: directory)
            try await notebook.resume(blank: Data())
            guard let id = notebook.active else { throw InkCheckFailure.assertion("missing first page") }
            first = id
            try await notebook.create(blank: Data())
            guard let added = notebook.active else { throw InkCheckFailure.assertion("missing second page") }
            second = added
            try require(first != second, "new page receives a distinct identity")
            guard let tool = PenSettings(request: ["color": "#882244", "width": 7.0, "custom": ["#882244"], "recents": ["#882244"]])
            else { throw InkCheckFailure.assertion("valid tool settings refused") }
            try notebook.updateTool(tool)
            try notebook.select(first)
        }

        let reopened = try InkNotebook(directory: directory)
        try await reopened.resume(blank: Data())
        let state = reopened.state(saving: false)
        let listing = state["pages"] as? [[String: String]]
        try require(listing?.map { $0["id"] } == [first.uuidString, second.uuidString], "page ordering survives reopen")
        try require(listing?.map { $0["title"] } == ["Page 1", "Page 2"], "page labels match ordering")
        try require(state["active"] as? String == first.uuidString, "reopen the selected page")
        let tool = state["tool"] as? [String: Any]
        try require(tool?["color"] as? String == "#882244" && tool?["width"] as? Double == 7, "reopen pen settings")
        print("PASS Exact state payload preserves ordered pages, selection, and pen settings")
    }

    @MainActor
    static func exercise(_ directory: URL) async throws -> (a: UUID, b: UUID, ink: Data) {
        let pages = try InkPages(directory: directory)
        let a = try await pages.create(archive: Data())
        let b = try await pages.create(archive: Data())
        let a1 = try needed(pages.replace(Data([1]), on: a))
        try require(try await pages.persist(a1), "first page A write")
        let b1 = try needed(pages.replace(Data([9]), on: b))
        try require(try await pages.persist(b1), "first page B write")
        let a2 = try needed(pages.replace(Data([2]), on: a))
        try require(try await pages.persist(a2), "second page A write")
        let undo = try needed(pages.undo(on: a))
        try require(try await pages.persist(undo), "A undo writes independently")
        try require(pages.snapshot(for: a)?.archive == Data([1]), "A undo restores A's own stroke")
        try require(pages.snapshot(for: b)?.archive == Data([9]), "A undo leaves B unchanged")
        try require(pages.snapshot(for: a)?.canRedo == true && pages.snapshot(for: b)?.canRedo == false,
                    "undo creates redo history on A only")
        print("PASS A/B isolation and page-local undo")

        let held = directory.deletingLastPathComponent().appendingPathComponent("held")
        // Hold the prior commit and make the real atomic write fail even under root.
        try FileManager.default.moveItem(at: directory, to: held)
        try Data().write(to: directory)
        let old = try needed(pages.replace(Data([4]), on: a))
        try await expectWriteFailure(pages, old)
        let ink = latestArchive()
        let latest = try needed(pages.replace(ink, on: a))
        try await expectWriteFailure(pages, latest)
        let pending = try await pages.open(a)
        try require(pending.pending && pending.archive == ink && pending.revision == 3, "newest edit remains pending")
        try require(try await !pages.persist(old), "older failed write is refused")

        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: held, to: directory)
        let aFile = directory.appendingPathComponent(a.uuidString).appendingPathExtension("folio-page")
        let previous = try PropertyListDecoder().decode(StoredPage.self, from: Data(contentsOf: aFile))
        try require(previous.ink == Data([1]) && previous.revision == 3, "failure preserves last disk commit")
        try require(try await pages.retry(a), "retry accepts the latest edit")
        try require(try await !pages.persist(old), "older write stays refused after recovery")
        try require(pages.snapshot(for: a)?.revision == 5, "recovery commits latest issued revision")
        try require(pages.snapshot(for: a)?.pending == false, "recovery clears pending")
        print("PASS failed latest write stays pending, rejects stale work, and recovers on retry")
        return (a, b, ink)
    }

    static func needed(_ edit: InkPages.Edit?) throws -> InkPages.Edit {
        guard let edit else { throw InkCheckFailure.assertion("expected a staged edit") }
        return edit
    }

    @MainActor
    static func expectWriteFailure(_ pages: InkPages, _ edit: InkPages.Edit) async throws {
        do {
            _ = try await pages.persist(edit)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain {
            return
        }
        throw InkCheckFailure.assertion("expected the atomic write to fail")
    }

    static func latestArchive() -> Data {
        #if canImport(PencilKit)
        let date = Date(timeIntervalSince1970: 42)
        let strokes = [PKInk(.pen, color: .red), PKInk(.marker, color: .blue)].enumerated().map { index, ink in
            let width: CGFloat = index == 0 ? 3 : 7
            let points = [10.0, 12.0].enumerated().map { offset, x in
                PKStrokePoint(location: CGPoint(x: x, y: 20), timeOffset: Double(offset) / 60,
                              size: CGSize(width: width, height: width), opacity: 1, force: 1,
                              azimuth: 0, altitude: 1)
            }
            return PKStroke(ink: ink, path: PKStrokePath(controlPoints: points, creationDate: date))
        }
        return PKDrawing(strokes: strokes).dataRepresentation()
        #else
        return Data([5, 10])
        #endif
    }
}
