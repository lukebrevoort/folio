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
        let arguments = Array(CommandLine.arguments.dropFirst())
        if !arguments.isEmpty {
            try require(arguments.count == 2 && arguments[0] == "--seed-reopen", "invalid fixture arguments")
            try await seedReopen(at: URL(fileURLWithPath: arguments[1], isDirectory: true))
            return
        }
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
        try await checkCreationFailure(at: root.appendingPathComponent("create-retry"), reopenBeforeRetry: false)
        try await checkCreationFailure(at: root.appendingPathComponent("create-reopen"), reopenBeforeRetry: true)
        print("PASS failed page publication has no ghost page on retry or reopen")
        try await checkInterruptedFirstPage(at: root.appendingPathComponent("first-page"))
        try await checkRejectedDrawing(at: root.appendingPathComponent("drawing"))
        try await checkEmptyIndex(at: root.appendingPathComponent("empty-index"))
        try await checkMissingSelection(at: root.appendingPathComponent("missing"))
        try await checkLibrary(at: root.appendingPathComponent("library"))
        try await checkNavigationWhileInkIsPending(at: root.appendingPathComponent("navigation"))
    }

    @MainActor
    static func seedReopen(at directory: URL) async throws {
        try require(FileManager.default.fileExists(atPath: directory.appendingPathComponent("folio-notebook.plist").path),
                    "reopen fixture requires the existing synthetic notebook")
        let notebook = try InkNotebook(directory: directory)
        guard let active = notebook.active else { throw InkCheckFailure.assertion("missing active page") }
        let snapshot = try await notebook.pages.open(active)
        #if canImport(PencilKit)
        let blank = try PKDrawing(data: snapshot.archive)
        try require(blank.strokes.isEmpty, "seed only the blank page created by the probe")
        #endif
        let edit = try needed(notebook.pages.replace(latestArchive(), on: active))
        try require(try await notebook.pages.persist(edit), "persist the two-stroke fixture")
        guard let tool = PenSettings(request: ["color": "#1e52ad", "width": 6.2, "custom": [], "recents": ["#1e52ad"]])
        else { throw InkCheckFailure.assertion("invalid fixture tool") }
        try notebook.updateTool(tool)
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
        try require(state["canvasMounted"] as? Bool == false, "storage state cannot claim a UIKit canvas")
        let listing = state["pages"] as? [[String: String]]
        try require(listing?.map { $0["id"] } == [first.uuidString, second.uuidString], "page ordering survives reopen")
        try require(listing?.map { $0["title"] } == ["Page 1", "Page 2"], "page labels match ordering")
        try require(state["active"] as? String == first.uuidString, "reopen the selected page")
        let tool = state["tool"] as? [String: Any]
        try require(tool?["color"] as? String == "#882244" && tool?["width"] as? Double == 7, "reopen pen settings")
        try require(tool?["custom"] as? [String] == ["#882244"], "reopen custom favorites")
        try require(tool?["recents"] as? [String] == ["#882244"], "reopen recent colors")
        print("PASS Exact state payload preserves ordered pages, selection, and pen settings")
    }

    @MainActor
    static func checkCreationFailure(at directory: URL, reopenBeforeRetry: Bool) async throws {
        var failPublication = true
        var notebook: InkNotebook? = try InkNotebook(directory: directory) { bytes, url in
            let decoded = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any]
            if failPublication, (decoded?["order"] as? [String])?.count == 3, decoded?["pendingCreation"] == nil {
                throw CocoaError(.fileWriteNoPermission)
            }
            try bytes.write(to: url, options: .atomic)
        }
        try await notebook?.resume(blank: Data([1]))
        guard let first = notebook?.active else { throw InkCheckFailure.assertion("missing original page A") }
        try await notebook?.create(blank: Data([2]))
        guard let second = notebook?.active else { throw InkCheckFailure.assertion("missing original page B") }
        let originals = [first.uuidString, second.uuidString]

        for _ in 0..<2 {
            do {
                try await notebook?.create(blank: Data([3]))
                throw InkCheckFailure.assertion("publication should have failed")
            } catch let error as CocoaError where error.code == .fileWriteNoPermission {}
            let listed = notebook?.state(saving: false)["pages"] as? [[String: String]]
            try require(listed?.map { $0["id"] } == originals && notebook?.active == second,
                        "failed attempts leave the original order and selection")
        }
        let raw = try await notebook?.pages.list() ?? []
        try require(raw.count == 3, "a single reserved file exists before final index publication")
        guard let reserved = raw.first(where: { $0 != first && $0 != second }) else {
            throw InkCheckFailure.assertion("missing reservation")
        }
        if reopenBeforeRetry {
            notebook = nil
            notebook = try InkNotebook(directory: directory)
            try await notebook?.resume(blank: Data())
            let listed = notebook?.state(saving: false)["pages"] as? [[String: String]]
            try require(listed?.map { $0["id"] } == originals && notebook?.active == second,
                        "reopen does not import the reserved page")
        }
        failPublication = false
        try await notebook?.create(blank: Data([4]))
        try require(try await notebook?.pages.list() == raw, "retry reuses the reserved identity")
        try require(notebook?.active == reserved, "retry selects exactly the reserved page")
        try require(notebook?.pages.snapshot(for: reserved)?.archive == Data([3]), "retry preserves staged bytes")
        notebook = nil

        let reopened = try InkNotebook(directory: directory)
        try await reopened.resume(blank: Data())
        let listed = reopened.state(saving: false)["pages"] as? [[String: String]]
        try require(listed?.map { $0["id"] } == originals + [reserved.uuidString], "one new page on reopen")
        try require(try await reopened.pages.open(first).archive == Data([1]), "preserve A's original ink")
        try require(try await reopened.pages.open(second).archive == Data([2]), "preserve B's original ink")
    }

    @MainActor
    static func checkRejectedDrawing(at directory: URL) async throws {
        let id: UUID
        do {
            let seed = try InkNotebook(directory: directory)
            try await seed.resume(blank: Data([1]))
            guard let selected = seed.active else { throw InkCheckFailure.assertion("fresh page") }
            id = selected
            try require(try await seed.pages.list() == [id], "one new page")
            print("PASS fresh notebook creates one selected page")
        }
        let file = directory.appendingPathComponent("folio-pages/\(id.uuidString).folio-page")
        let valid = try Data(contentsOf: file)
        var record = try PropertyListSerialization.propertyList(from: valid, format: nil) as! [String: Any]
        record["ink"] = Data([0])
        let rejected = try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
        try rejected.write(to: file)
        let book = try InkNotebook(directory: directory)
        try await book.resume(blank: Data())
        func validate(_ bytes: Data) throws {
            if bytes != Data([1]) { throw InkCheckFailure.assertion("invalid synthetic drawing") }
        }
        await book.checkResume(validate: validate)
        try require(book.state(saving: false)["active"] as? String == "", "invalid drawing requires recovery")
        try valid.write(to: file)
        try await book.enterWriter(pageID: id, recover: true, validate: validate)
        try require(book.pages.snapshot(for: id)?.archive == Data([1]), "same-session restore")
        print("PASS restored drawing opens on explicit retry without restart")

        try book.showLibrary(pageID: id)
        try rejected.write(to: file)
        do {
            try await book.enterWriter(pageID: id) { _ in }
            throw InkCheckFailure.assertion("warm divergence must be refused even for decodable bytes")
        } catch InkNotebook.NavigationError.unavailable {}
        try require(book.pages.snapshot(for: id)?.archive == Data([1]), "keep trusted bytes")
        print("PASS divergent durable bytes cannot replace a validated warm page")
    }

    @MainActor
    static func checkEmptyIndex(at directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let index = directory.appendingPathComponent("folio-notebook.plist")
        let record: [String: Any] = ["order": [String](), "active": UUID().uuidString, "tool": PenSettings.initial.reply]
        let before = try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
        try before.write(to: index)
        let book = try InkNotebook(directory: directory)
        var refused = false
        do { try await book.resume(blank: Data()) } catch { refused = true }
        try require(try Data(contentsOf: index) == before, "empty catalog index was rewritten")
        try require(try await book.pages.list().isEmpty, "empty catalog gained a replacement page")
        try require(refused, "corrupt catalog requires explicit recovery")
        print("PASS stale active with empty order refused, index byte-identical and no replacement page")
    }

    @MainActor
    static func checkInterruptedFirstPage(at directory: URL) async throws {
        let index = directory.appendingPathComponent("folio-notebook.plist")
        let reserved: UUID
        do {
            var writes = 0
            let seed = try InkNotebook(directory: directory) { bytes, url in
                writes += 1
                if writes == 2 { throw CocoaError(.fileWriteUnknown) }
                try bytes.write(to: url)
            }
            do {
                try await seed.resume(blank: Data([7]))
                throw InkCheckFailure.assertion("expected interrupted first page")
            } catch let error as CocoaError where error.code == .fileWriteUnknown {}
            let record = try PropertyListSerialization.propertyList(from: Data(contentsOf: index), format: nil) as! [String: Any]
            reserved = UUID(uuidString: record["pendingCreation"] as! String)!
        }
        let book = try InkNotebook(directory: directory)
        try await book.resume(blank: Data([9]))
        try require(try await book.pages.list() == [reserved], "reuse reservation")
        try require(book.active == reserved && book.pages.snapshot(for: reserved)?.archive == Data([7]),
                    "keep original first archive")
        print("PASS interrupted first-page publication resumes same UUID and bytes")
    }

    @MainActor
    static func checkMissingSelection(at root: URL) async throws {
        for invalid in [nil, UUID()] as [UUID?] {
            let directory = root.appendingPathComponent(UUID().uuidString)
            let index = directory.appendingPathComponent("folio-notebook.plist")
            let page: UUID
            do {
                let book = try InkNotebook(directory: directory)
                try await book.resume(blank: Data([8]))
                guard let id = book.active else { throw InkCheckFailure.assertion("seed") }
                page = id
            }
            var record = try PropertyListSerialization.propertyList(
                from: Data(contentsOf: index), format: nil) as! [String: Any]
            record["active"] = invalid?.uuidString
            let bytes = try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
            try bytes.write(to: index)
            let cold = try InkNotebook(directory: directory)
            try await cold.resume(blank: Data())
            await cold.checkResume { _ in }
            try require(cold.state(saving: false)["active"] as? String == "", "no inferred selection")
            try require(try Data(contentsOf: index) == bytes, "recovery prompt preserves original index")
            try await cold.enterWriter(pageID: page, recover: true) { _ in }
            try require(cold.active == page && !cold.inLibrary, "explicit page choice")
        }
        print("PASS absent and unknown selected IDs require explicit recovery without rewriting index")
    }

    @MainActor
    static func checkLibrary(at directory: URL) async throws {
        let files = FileManager.default
        let pages = directory.appendingPathComponent("folio-pages")
        func bytes() throws -> [String: Data] {
            var snapshot = [String: Data]()
            for path in try files.subpathsOfDirectory(atPath: directory.path) {
                let url = directory.appendingPathComponent(path)
                if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                    snapshot[path] = try Data(contentsOf: url)
                }
            }
            return snapshot
        }
        let first: UUID, second: UUID
        do {
            let seed = try InkNotebook(directory: directory)
            try await seed.resume(blank: Data([1]))
            first = seed.active!
            try await seed.create(blank: Data([2]))
            second = seed.active!
        }
        let before = try bytes()
        do {
            let book = try InkNotebook(directory: directory)
            try await book.resume(blank: Data())
            await book.checkResume { _ in }
            try require(book.inLibrary && book.active == second, "home preserves page 2")
            do {
                try await book.enterWriter(pageID: first) { _ in }
                throw InkCheckFailure.assertion("stale Continue must fail")
            } catch InkNotebook.NavigationError.stalePage {}
            try await book.enterWriter(pageID: second) { _ in }
            try require(!book.inLibrary && book.active == second, "Continue uses page 2")
            try book.showLibrary(pageID: second)
            try require(try book.inLibrary && bytes() == before, "no legacy file changes")
            print("PASS Library → Page 2 → Library, stale page refused, zero bytes changed across \(before.count) files")

            try await book.enterWriter(pageID: second) { _ in }
            let held = directory.appendingPathComponent("held")
            try files.moveItem(at: pages, to: held)
            try Data().write(to: pages)
            let edit = try needed(book.stageCapture(Data([3]), on: second))
            try await expectWriteFailure(book.pages, edit)
            do {
                try book.showLibrary(pageID: second)
                throw InkCheckFailure.assertion("failed save must block Library")
            } catch InkNotebookError.unsavedInk {}
            try require(!book.inLibrary && book.active == second && book.state(saving: false)["failed"] as? Bool == true
                        && book.pages.snapshot(for: second)?.archive == Data([3]), "keep unsaved page visible")
            try files.removeItem(at: pages)
            try files.moveItem(at: held, to: pages)
            try require(try await book.pages.retry(second), "retry")
            try book.showLibrary(pageID: second)
            let late = try needed(book.stageCapture(Data([4]), on: second))
            try require(!book.inLibrary, "late capture exposes writer")
            try require(try await book.pages.persist(late), "save late capture")
            try book.showLibrary(pageID: second)
        }
        let reopened = try InkNotebook(directory: directory)
        try await reopened.resume(blank: Data())
        let latest = try await reopened.pages.open(second)
        try await reopened.enterWriter(pageID: second) { _ in }
        try require(reopened.active == second && latest.archive == Data([4]), "same page and last bytes")
        try require(try await reopened.pages.open(first).archive == Data([1]), "first page untouched")
        print("PASS failed save keeps Page 2, retry, late capture and same-page reopen")
        try reopened.showLibrary(pageID: second)
        let file = pages.appendingPathComponent(second.uuidString + ".folio-page")
        let saved = try Data(contentsOf: file)
        try files.removeItem(at: file)
        for recover in [false, true] {
            do {
                try await reopened.enterWriter(pageID: second, recover: recover) { _ in }
                throw InkCheckFailure.assertion("cached bytes cannot mask a missing file")
            } catch InkNotebook.NavigationError.unavailable {}
            try require(reopened.inLibrary && reopened.state(saving: false)["active"] as? String == "",
                        "unavailable selection must normalize to none")
        }
        try saved.write(to: file)
        try await reopened.enterWriter(pageID: second, recover: true) { _ in }
        try require(!reopened.inLibrary && reopened.active == second, "retry after file recovery")
        print("PASS missing durable page refused twice despite cache, restored page opens")

    }

    @MainActor
    static func checkNavigationWhileInkIsPending(at directory: URL) async throws {
        let notebook = try InkNotebook(directory: directory)
        try await notebook.resume(blank: Data())
        guard let a = notebook.active else { throw InkCheckFailure.assertion("missing page A") }
        try await notebook.create(blank: Data())
        guard let b = notebook.active else { throw InkCheckFailure.assertion("missing page B") }
        try notebook.select(a)
        _ = try await notebook.pages.open(b) // The destination may finish loading before a final callback.
        let stale = try needed(notebook.pages.replace(Data([1]), on: a))
        let latest = try needed(notebook.pages.replace(Data([2]), on: a))
        do {
            try notebook.select(b)
            throw InkCheckFailure.assertion("late bytes must stop navigation until saved")
        } catch InkNotebookError.unsavedInk {}
        do {
            try await notebook.create(blank: Data())
            throw InkCheckFailure.assertion("unsaved ink must stop new-page navigation")
        } catch InkNotebookError.unsavedInk {}
        try require(notebook.active == a && notebook.pages.snapshot(for: a)?.archive == Data([2]),
                    "latest ink remains selected and visible in the model")
        try require(try await !notebook.pages.persist(stale), "stale callback work is refused")
        try require(try await notebook.pages.persist(latest), "latest callback is saved")
        try notebook.select(b)
        try require(notebook.pages.snapshot(for: b)?.archive == Data(), "navigation leaves unrelated ink unchanged")
        print("PASS late callback bytes block navigation until saved")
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
