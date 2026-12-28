import Foundation

/// The catalog, writer lock, archive, and navigation are production code.
/// One direct call can file a book on the currently displayed flat visit.
/// A second call must fail until the real owner installs the rotated visit.
/// Further edits deliberately exercise only the separate metadata model.
@main @MainActor
private struct FilingCheck {
    // One fresh ordinary notebook with no imported PDF or filed books.
    static func checkFolders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("folders-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let file = root.appendingPathComponent("folio-library-layout.plist")
        let catalog = try await PDFLibrary(root: root, blank: Data(), reader: testReader,
                                           decode: { _ in }, prepare: { PDFUnderlay($0) })
        let nav = try WriterNavigation(writer: catalog.ordinary.writer, catalog: catalog,
                                       settled: { true }, decode: { _ in })
        guard case let .page(source)? = nav.committedLocation,
              await nav.routes.returnToLibrary(from: source) == .selected,
              case let .library(first)? = nav.committedLocation else { fatalError("Expected Library") }
        let packet = ["op": "fileNotebook", "visit": first.visit.uuidString, "folder": "",
                      "title": "Studio", "destination": "createFolder"]
        for key in packet.keys {
            precondition(FilingVisit.Request(packet.filter { $0.key != key }) == nil)
        }
        for (key, value) in [("book", source.book.uuidString), ("page", source.pageID.uuidString),
                             ("value", ""), ("folder", source.book.uuidString), ("title", ""),
                             ("visit", "old"), ("op", "openNotebook"), ("destination", "renameFolder"),
                             ("destination", "new")] {
            precondition(FilingVisit.Request(packet.merging([key: value]) { _, v in v }) == nil)
        }
        var mixed: [String: Any] = packet
        mixed["title"] = 12
        precondition(FilingVisit.Request(mixed) == nil)
        let create = FilingVisit.Request(packet)!
        var calls = 0
        let blocked = nav.fileNotebook(create) { calls += 1; return calls == 1 }
        precondition(blocked == nil && calls == 2 && nav.filingVisit == first.visit)
        precondition(!FileManager.default.fileExists(atPath: file.path))
        guard let visit = nav.fileNotebook(create, admitted: { true }),
              case let .library(second)? = nav.committedLocation,
              let folder = second.items.first(where: { $0.kind == .folder }) else { fatalError("Missing folder") }
        precondition(second.visit == visit && visit != first.visit && folder.title == "Studio")
        precondition(folder.parentID == nil && folder.pageIDs.isEmpty && second.items.count == first.items.count + 1)
        precondition(nav.fileNotebook(create) { true } == nil && nav.filingVisit == visit)
        var rename = ["op": "fileNotebook", "visit": visit.uuidString, "folder": folder.id.uuidString,
                      "title": "Sketches", "destination": "renameFolder"]
        let edit = FilingVisit.Request(rename)!
        rename["folder"] = "invalid"
        precondition(FilingVisit.Request(rename) == nil)
        rename["folder"] = source.book.uuidString
        let bytes = try Data(contentsOf: file)
        precondition(nav.fileNotebook(FilingVisit.Request(rename)!) { true } == nil)
        precondition(nav.filingVisit == visit && (try? Data(contentsOf: file)) == bytes)
        guard let fresh = nav.fileNotebook(edit, admitted: { true }),
              case let .library(last)? = nav.committedLocation else { fatalError("Missing renamed folder") }
        precondition(fresh != visit && last.visit == fresh && nav.fileNotebook(edit) { true } == nil)
        precondition(last.items.first?.id == folder.id && last.items.first?.title == "Sketches")
        precondition(last.items.filter { $0.kind == .notebook } == first.items)
        precondition(last.recent == first.recent && last.positions == first.positions)
        let reloaded = try NotebookOrganization(root: root).read(catalog.shelf(visit: fresh))
        precondition(reloaded.shelf == last)
        var blank = packet
        blank["destination"] = "createNotebook"
        blank["visit"] = fresh.uuidString
        blank["folder"] = folder.id.uuidString
        precondition(FilingVisit.Request(blank) == nil)
        blank["folder"] = ""
        let add = FilingVisit.Request(blank)!
        var admissions = 0
        let denied = await nav.applyFiling(add) { admissions += 1; return admissions == 1 }
        precondition(denied == nil && admissions > 1 && nav.committedLocation == .library(last))
        guard let next = await nav.applyFiling(add, admitted: { true }), next != fresh,
              case let .library(created)? = nav.committedLocation,
              let book = created.items.first(where: { $0.title == "Studio" }) else {
            fatalError("Missing blank notebook")
        }
        precondition(book.pageIDs.count == 1 && book.id != source.book && created.recent == last.recent)
        let replay = await nav.applyFiling(add) { true }
        blank["visit"] = next.uuidString
        blank["title"] = " studio "
        let duplicate = await nav.applyFiling(FilingVisit.Request(blank)!) { true }
        precondition(replay == nil && duplicate == nil && nav.committedLocation == .library(created))
        precondition(catalog.current.savedPage == source && catalog.shelf(visit: next).items.count == 2)
        let beforeTrash = try Data(contentsOf: file)
        let remove = FilingVisit.Request.trash(.init(visit: next, id: book.id, title: book.title, action: .trashNotebook))
        let wrong = FilingVisit.Request.trash(.init(visit: next, id: book.id, title: book.title, action: .trashFolder))
        precondition(nav.fileNotebook(wrong) { true } == nil)
        var checks = 0
        let veto = nav.fileNotebook(remove) { checks += 1; return checks == 1 }
        precondition(veto == nil && checks == 2 && nav.filingVisit == next)
        precondition((try? Data(contentsOf: file)) == beforeTrash)
        guard let deleted = nav.fileNotebook(remove, admitted: { true }),
              case let .library(hidden)? = nav.committedLocation else { fatalError("Missing Trash") }
        let item = hidden.items.first { $0.id == book.id }!
        precondition(item.kind == .trashedNotebook && item.pageIDs.isEmpty)
        precondition(!hidden.allows(folder: nil, book: book.id, page: book.pageIDs[0]))
        precondition(hidden.recent == source.book && hidden.positions == last.positions)
        precondition(nav.fileNotebook(remove) { true } == nil)
        let restore = FilingVisit.Request.trash(.init(visit: deleted, id: book.id, title: book.title, action: .restoreNotebook))
        let savedTrash = try Data(contentsOf: file)
        var dict = try PropertyListSerialization.propertyList(from: savedTrash, format: nil) as! [String: Any]
        precondition(dict["version"] as? Int == 2)
        dict["trash"] = [book.id.uuidString, book.id.uuidString.lowercased()]
        let damaged = try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        try damaged.write(to: file, options: .atomic)
        precondition(nav.fileNotebook(restore) { true } == nil)
        precondition((try? Data(contentsOf: file)) == damaged)
        try savedTrash.write(to: file, options: .atomic)
        guard let restored = nav.fileNotebook(restore, admitted: { true }),
              case let .library(recovered)? = nav.committedLocation else { fatalError("Missing restored notebook") }
        precondition(restored != deleted && recovered.items == created.items && recovered.positions == created.positions)
        precondition(recovered.recent == created.recent && nav.fileNotebook(restore) { true } == nil)
        print("PASS Trash owner loss, wrong kind, hidden open, replay, damaged metadata refusal and exact restoration")
        print("PASS blank root only, ownership loss, retry, stale replay, name collision and preserved Continue")
        print("PASS strict folder packets, owner loss, Retry, replay, empty folder identity and reopened projection")
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        precondition(FileManager.default.fileExists(atPath: root.appendingPathComponent(".synthetic-test").path))
        let file = root.appendingPathComponent("folio-library-layout.plist")
        let storage = NotebookOrganization(root: root)
        // Trigger a real metadata change at the PDF load/commit boundary.
        final class DuringLoad { var update: (() throws -> Void)? }
        let load = DuringLoad()
        let catalog = try await PDFLibrary(root: root, blank: Data(), reader: testReader,
                                           decode: { _ in }, prepare: {
            try load.update?()
            return PDFUnderlay($0)
        })
        let nav = try WriterNavigation(writer: catalog.ordinary.writer, catalog: catalog,
                                       settled: { true }, decode: { _ in })
        guard case let .page(source)? = nav.committedLocation,
              await nav.routes.returnToLibrary(from: source) == .selected,
              case let .library(shown)? = nav.committedLocation else { fatalError("No settled Library") }
        let raw = catalog.shelf(visit: shown.visit)
        precondition(nav.canFile(visit: shown.visit))
        precondition(raw.items.count == 3 && raw.recent == source.book && raw.items[2].id == source.book)
        let ordinary = raw.items[0], a = raw.items[1], b = raw.items[2]
        precondition(a.pageIDs.count == 2 && b.pageIDs.count == 2 && source.pageID == b.pageIDs[1])
        let binding = FilingVisit.Binding(catalog)
        let owner = try FilingVisit(binding, owner: nav, source: source, visit: raw.visit)
        var view = try storage.read(raw)
        precondition(shown == view.shelf)
        func admission() -> Bool {
            !nav.routes.busy && !nav.routes.needsRecovery && nav.committedLocation == .library(raw) &&
                catalog.shelf(visit: raw.visit) == raw
        }
        func command(_ item: SavedShelf.Item, _ title: String, _ destination: String,
                     _ value: String, from: UUID? = nil) -> [String: String] {
            let page = raw.positions.first { $0.notebookID == item.id }!.pageID
            return ["op": "fileNotebook", "visit": view.shelf.visit.uuidString, "page": page.uuidString,
                    "book": item.id.uuidString, "folder": from?.uuidString ?? "", "title": title,
                    "destination": destination, "value": value]
        }
        func refused(_ rawRequest: [String: String]) {
            let bytes = try? Data(contentsOf: file)
            if let request = FilingVisit.Request(rawRequest) {
                if (try? owner.filing(request, admitted: admission)) != nil { fatalError("Unexpected owner edit") }
                guard case let .notebook(edit, page) = request else { fatalError("Expected notebook packet") }
                if page == view.shelf.positions.first(where: { $0.notebookID == edit.book })?.pageID,
                   (try? storage.apply(edit, to: view) { catalog.shelf(visit: view.shelf.visit) }) != nil {
                    fatalError("Accepted invalid filing")
                }
            }
            precondition((try? Data(contentsOf: file)) == bytes)
        }
        func fileBook(_ packet: [String: String]) throws {
            let held = view.shelf
            guard case let .notebook(edit, _)? = FilingVisit.Request(packet) else { fatalError("Expected notebook") }
            let next = try storage.apply(edit, to: view) { catalog.shelf(visit: held.visit) }
            precondition(next.shelf.visit != held.visit && next.shelf.positions == raw.positions)
            precondition(next.shelf.recent == raw.recent && catalog.shelf(visit: raw.visit) == raw)
            for item in raw.items {
                precondition(next.shelf.items.first(where: { $0.id == item.id })?.pageIDs == item.pageIDs)
            }
            view = next
            refused(packet)
        }
        func folder(_ name: String) -> UUID {
            view.shelf.items.first(where: { $0.kind == .folder && $0.title == name })!.id
        }
        if CommandLine.arguments[2] == "seed" {
            try await checkFolders()
            precondition(raw == view.shelf && !FileManager.default.fileExists(atPath: file.path))
            let otherRoot = FileManager.default.temporaryDirectory.appendingPathComponent("unrelated-\(UUID())")
            try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: false)
            let otherCatalog = try await PDFLibrary(root: otherRoot, blank: Data(), reader: testReader,
                                                   decode: { _ in }, prepare: { PDFUnderlay($0) })
            let other = FilingVisit.Binding(otherCatalog)
            let wrong = try? FilingVisit(other, owner: nav, source: otherCatalog.current.savedPage!, visit: raw.visit)
            precondition(wrong == nil)
            precondition(catalog.current.writer !== catalog.ordinary.writer)
            let first = command(a,"Dynamics","new","Studio")
            for key in first.keys { refused(first.filter { $0.key != key }) }
            for (key,value) in [("folder","invalid"), ("book",b.id.uuidString), ("visit",UUID().uuidString),
                                ("page",a.pageIDs[0].uuidString), ("title","  "), ("value",""),
                                ("op","openNotebook"), ("extra","ignored"), ("destination","root")] {
                refused(first.merging([key:value]) { _,value in value })
            }
            precondition(owner.permitsOpen(visit: raw.visit, folder: nil, book: a.id, page: a.pageIDs[1]))
            let request = FilingVisit.Request(first)!
            let picker = await nav.importPDF(visit: raw.visit) {
                precondition(!nav.canFile(visit: raw.visit) && nav.fileNotebook(request) { true } == nil)
                let collision = try? owner.filing(request) { true }
                precondition(collision == nil && !FileManager.default.fileExists(atPath: file.path))
                return nil
            }
            precondition(picker == .cancelled)
            var calls = 0
            let lost = nav.fileNotebook(request) {
                calls += 1
                return calls == 1 && admission()
            }
            precondition(lost == nil && calls == 2 && !FileManager.default.fileExists(atPath: file.path))
            let changed = try owner.filing(request, admitted: admission)
            precondition(changed.shelf.visit != raw.visit && changed.shelf.positions == raw.positions)
            for wrongRoot in [otherRoot,catalog.current.writer.paperDirectory] {
                precondition(!FileManager.default.fileExists(atPath: wrongRoot.appendingPathComponent(file.lastPathComponent).path))
            }
            precondition(FileManager.default.fileExists(atPath: file.path))
            print("PASS bound to the locked ordinary writer, unrelated root and active PDF directory untouched")
            view = try storage.read(catalog.shelf(visit: changed.shelf.visit))
            precondition(view.shelf == changed.shelf)
            let studio = folder("Studio")
            let unchanged = try Data(contentsOf: file)
            let stale = try? owner.filing(request, admitted: admission)
            precondition(stale == nil && (try? Data(contentsOf: file)) == unchanged)
            let second = command(b,"Dynamics","new","Field")
            // Faking admission cannot install this value on WriterNavigation.
            let notInstalled = try? changed.filing(FilingVisit.Request(second)!) { true }
            precondition(notInstalled == nil && (try? Data(contentsOf: file)) == unchanged)
            precondition(!changed.permitsOpen(visit: changed.shelf.visit, folder: studio,
                                             book: a.id, page: a.pageIDs[1]))
            print("PASS one direct edit on actual current visit, picker collision, final admission loss, replay and unpublished visit rejected")
            try fileBook(second)
            let field = folder("Field")
            precondition(studio != field)
            refused(command(a,"Dynamics","folder",field.uuidString,from:studio))
            refused(command(b,"Notes","root",""))
            refused(command(a,"Notes","root","",from:field))
            try fileBook(command(ordinary,"Field notes","folder",studio.uuidString))
            try fileBook(command(ordinary,"Field notes","folder",field.uuidString,from:studio))
            try fileBook(command(ordinary,"Field notes","root","",from:field))
            print("PASS filing model with locked catalog, two same-title PDFs, rename, move between folders and root")
        }
        let studio = folder("Studio"), field = folder("Field")
        let reopened = try storage.read(catalog.shelf(visit: view.shelf.visit))
        precondition(reopened.shelf == view.shelf)
        for (book,expected,other) in [(a,studio,field),(b,field,studio)] {
            let shown = view.shelf.items.first { $0.id == book.id }!
            precondition(shown.title == "Dynamics" && shown.parentID == expected)
            func permits(_ folder: UUID?, _ visit: UUID, _ page: UUID) -> Bool {
                let flat = catalog.shelf(visit: view.shelf.visit)
                return (try? storage.permitsOpen(view, current: flat, visit: visit,
                                                 folder: folder, book: book.id, page: page)) == true
            }
            precondition(permits(expected,view.shelf.visit,book.pageIDs[1]))
            precondition(!permits(other,view.shelf.visit,book.pageIDs[1]))
            precondition(!permits(expected,view.shelf.visit,book.pageIDs[0]))
            precondition(!permits(expected,UUID(),book.pageIDs[1]))
            precondition(permits(nil,view.shelf.visit,book.pageIDs[1]) == (book.id == raw.recent))
        }
        precondition(view.shelf.items.first(where: { $0.id == ordinary.id })?.parentID == nil)
        // Direct metadata edits above did not publish a visit on the owner.
        // The held root Continue must refuse even though the saved page matches.
        let actual = WriterCommand(["op":"openNotebook", "book":b.id.uuidString,
            "page":source.pageID.uuidString, "visit":raw.visit.uuidString, "source":"", "revision":"", "folder":""])!
        let before = try Data(contentsOf:file)
        if CommandLine.arguments[2] == "seed" {
            let stale = await nav.navigate(actual)
            precondition(stale == .ignored && !nav.canFile(visit: raw.visit) && nav.committedLocation == .library(shown))
            print("PASS direct sidecar change retires even an otherwise correct Continue")
            return
        }
        let resumed = await nav.navigate(actual)
        precondition(resumed == .selected && nav.book == b.id && nav.writer.active == source.pageID)
        let edit = FilingVisit.Request(command(b,"Stale","root","",from:field))!
        let afterExit = try? owner.filing(edit) { true }
        precondition(afterExit == nil && (try? Data(contentsOf:file)) == before)
        print("PASS current position only, sibling and obsolete lease rejected, raw Continue retires prior source")

        guard case let .page(resumable)? = nav.committedLocation,
              await nav.routes.returnToLibrary(from: resumable) == .selected,
              case let .library(fresh)? = nav.committedLocation else { fatalError("No new visit") }
        let captured = try storage.read(catalog.shelf(visit: fresh.visit))
        precondition(fresh.visit != shown.visit && captured.shelf == fresh && nav.canFile(visit: fresh.visit))
        // A real PDF load is allowed to finish. Publication must consult the
        // captured folder and layout again after the last suspension.
        let child = WriterCommand(["op":"openNotebook", "book":a.id.uuidString,
            "page":a.pageIDs[1].uuidString, "visit":fresh.visit.uuidString, "source":"", "revision":"",
            "folder":studio.uuidString])!
        precondition(nav.accepts(child))
        var changed = false
        load.update = {
            let edit = NotebookOrganization.Edit(visit: fresh.visit, book: a.id, from: studio,
                                                  title: "Moved during load", destination: .root)
            _ = try storage.apply(edit, to: captured) { catalog.shelf(visit: fresh.visit) }
            changed = true
        }
        let refusedOpen = await nav.navigate(child)
        precondition(changed && refusedOpen == .refused && nav.committedLocation == .library(fresh))
        precondition(!nav.canFile(visit: fresh.visit) && catalog.shelf(visit: raw.visit) == raw)
        print("PASS folder change during actual PDF load cannot change the active book or Continue")
    }
}
