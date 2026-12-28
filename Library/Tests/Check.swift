import Foundation

// stdin is a real shelf from the primary Linux writer. Never fabricate
// notebook or page identifiers to get a successful projection.
@main @MainActor
struct Check {
    typealias Layout = NotebookOrganization

    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        precondition(FileManager.default.fileExists(atPath: root.appendingPathComponent(".synthetic-test").path))
        let store = Layout(root: root)
        let catalog = try JSONDecoder().decode(SavedShelf.self, from: FileHandle.standardInput.readDataToEndOfFile())
        let old = try store.read(catalog)
        if CommandLine.arguments[2] == "read" {
            try FileHandle.standardOutput.write(contentsOf: JSONSerialization.data(withJSONObject: old.shelf.payload!))
            return
        }
        precondition(CommandLine.arguments[2] == "exercise" && old.shelf == catalog && catalog.items.count == 3)
        let recent = catalog.recent!
        let original = catalog.items[0].id
        let other = catalog.items[1].id
        precondition(recent != original && recent != other)
        let position = catalog.positions.first { $0.notebookID == recent }!
        let file = root.appendingPathComponent("folio-library-layout.plist")

        // An unrelated rename must not silently discard either entry for a
        // book without a saved position. Compare UUIDs across letter case.
        let damaged = FileManager.default.temporaryDirectory.appendingPathComponent("folio-duplicate-\(UUID())")
        try FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: false)
        let duplicateStore = Layout(root: damaged)
        let duplicateFile = damaged.appendingPathComponent(file.lastPathComponent)
        let partial = SavedShelf(visit: catalog.visit, items: catalog.items,
                                 positions: catalog.positions.filter { $0.notebookID != other }, recent: recent)
        let rename = Layout.Edit(visit: partial.visit, book: original, from: nil, title: "Renamed", destination: .root)
        let generation = UUID().uuidString
        func encode(_ books: [Any]) throws -> Data {
            let plist: [String: Any] = ["version": 1, "generation": generation, "folders": [], "books": books]
            return try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        }
        try encode([other.uuidString, ["title": "Conflicting"]]).write(to: duplicateFile)
        let held = try duplicateStore.read(partial)
        for key in [other.uuidString, other.uuidString.lowercased()] {
            let bytes = try encode([other.uuidString, ["title": "Original"], key, ["title": "Conflicting"]])
            try bytes.write(to: duplicateFile)
            if (try? duplicateStore.read(partial)) != nil { fatalError("Ambiguous book placement accepted") }
            if (try? duplicateStore.apply(rename, to: held) { partial }) != nil { fatalError("Damaged layout edited") }
            precondition((try? Data(contentsOf: duplicateFile)) == bytes)
        }
        print("PASS repeated notebook IDs refused on read and edit, bytes unchanged")

        func refused(_ test: () throws -> Void) {
            let before = try? Data(contentsOf: file)
            do {
                try test()
                fatalError("Unexpected metadata write")
            } catch {
                precondition((try? Data(contentsOf: file)) == before)
            }
        }

        // Use a second disposable sidecar to keep the browser fixture unchanged.
        let foldersRoot = damaged.appendingPathComponent("folders")
        try FileManager.default.createDirectory(at: foldersRoot, withIntermediateDirectories: false)
        let folders = Layout(root: foldersRoot)
        let initial = try folders.read(catalog)
        let create = Layout.FolderEdit(visit: catalog.visit, folder: nil, title: "  Studio  ")
        let created = try folders.apply(create, to: initial) { catalog }
        let studio = created.shelf.items[0]
        precondition(studio.kind == .folder && studio.parentID == nil && studio.title == "Studio")
        precondition(studio.pageIDs.isEmpty && Array(created.shelf.items.dropFirst()) == catalog.items)
        let loaded = try folders.read(catalog)
        let sidecar = foldersRoot.appendingPathComponent(file.lastPathComponent)
        let before = try Data(contentsOf: sidecar)
        for bad in [Layout.FolderEdit(visit: UUID(), folder: studio.id, title: "Old"),
                    .init(visit: catalog.visit, folder: nil, title: "studio"),
                    .init(visit: catalog.visit, folder: studio.id, title: "Studio"),
                    .init(visit: catalog.visit, folder: studio.id, title: "  "),
                    .init(visit: catalog.visit, folder: original, title: "Book"),
                    .init(visit: catalog.visit, folder: UUID(), title: "Ghost")] {
            precondition((try? folders.apply(bad, to: loaded) { catalog }) == nil)
        }
        precondition((try? Data(contentsOf: sidecar)) == before)
        let move = Layout.Edit(visit: catalog.visit, book: recent, from: nil, title: nil, destination: .folder(studio.id))
        let filed = try folders.apply(move, to: loaded) { catalog }
        let renameFolder = Layout.FolderEdit(visit: catalog.visit, folder: studio.id, title: "Projects")
        precondition((try? folders.apply(renameFolder, to: loaded) { catalog }) == nil)
        let view = try folders.read(catalog)
        let renamed = try folders.apply(renameFolder, to: view) { catalog }
        precondition(renamed.shelf.items[0].id == studio.id && renamed.shelf.items[0].title == "Projects")
        precondition(renamed.shelf.items.dropFirst() == filed.shelf.items.dropFirst())
        precondition(renamed.shelf.recent == recent && renamed.shelf.positions == catalog.positions)
        precondition(renamed.shelf.allows(folder: studio.id, book: recent, page: position.pageID))
        print("PASS empty folder, invalid targets, replay, name conflicts and occupied folder rename")

        let filing = Layout.Edit(visit: catalog.visit, book: recent, from: nil, title: "  Dynamics  ",
                                 destination: .newFolder("Studio"))
        refused { _ = try store.apply(filing, to: old) { nil } }
        refused { _ = try Layout(root: root).apply(filing, to: old) { catalog } }
        refused {
            _ = try store.apply(.init(visit: UUID(), book: recent, from: nil, title: "Expired",
                                      destination: .root), to: old) { catalog }
        }
        // A genuinely failed atomic publication, in this disposable test only.
        let missing = root.appendingPathComponent("absent")
        let cannotWrite = Layout(root: missing)
        let empty = try cannotWrite.read(catalog)
        refused { _ = try cannotWrite.apply(filing, to: empty) { catalog } }
        precondition(!FileManager.default.fileExists(atPath: missing.path))

        let changed = SavedShelf(visit: catalog.visit, items: catalog.items,
                                 positions: catalog.positions, recent: original)
        refused { _ = try store.apply(filing, to: old) { changed } }
        let unavailable = SavedShelf(visit: catalog.visit, items: catalog.items,
                                     positions: catalog.positions.filter { $0.notebookID != recent }, recent: nil)
        let inactive = try store.read(unavailable)
        refused { _ = try store.apply(filing, to: inactive) { unavailable } }
        var checks = 0
        refused {
            _ = try store.apply(filing, to: old) {
                checks += 1
                return checks == 1 ? catalog : nil
            }
        }
        for name in ["   ", "bad\nname", String(repeating: "x", count: 101), "mY NotEbook"] {
            let bad = Layout.Edit(visit: catalog.visit, book: recent, from: nil, title: name, destination: .root)
            refused { _ = try store.apply(bad, to: old) { catalog } }
        }
        for id in [UUID(), position.pageID] {
            refused {
                _ = try store.apply(.init(visit: catalog.visit, book: id, from: nil, title: "Ghost",
                                          destination: .root), to: old) { catalog }
            }
        }
        let edited = try store.apply(filing, to: old) { catalog }
        refused { _ = try store.apply(filing, to: old) { catalog } }
        let folder = edited.shelf.items.first { $0.kind == .folder }!.id
        precondition(edited.shelf.visit != catalog.visit && edited.shelf.recent == recent)
        precondition(edited.shelf.positions == catalog.positions)
        precondition(edited.shelf.allows(folder: nil, book: recent, page: position.pageID))
        precondition(edited.shelf.allows(folder: folder, book: recent, page: position.pageID))
        precondition(!edited.shelf.allows(folder: UUID(), book: recent, page: position.pageID))
        precondition(!edited.shelf.allows(folder: folder, book: other, page: position.pageID))

        // Re-enter with the actual catalog afresh, independently of its display names.
        let current = try store.read(catalog)
        func admits(_ from: UUID?, _ visit: UUID, _ id: UUID) throws -> Bool {
            try store.permitsOpen(current, current: catalog, visit: visit, folder: from, book: id, page: position.pageID)
        }
        let admission = try [admits(folder, catalog.visit, recent), admits(nil, catalog.visit, recent),
                             admits(UUID(), catalog.visit, recent), admits(folder, UUID(), recent),
                             admits(folder, catalog.visit, other)]
        precondition(admission == [true, true, false, false, false])
        func change(_ id: UUID, _ from: UUID?, _ title: String?, _ to: Layout.Destination) throws {
            let view = try store.read(catalog)
            _ = try store.apply(.init(visit: catalog.visit, book: id, from: from, title: title,
                                      destination: to), to: view) { catalog }
        }
        refused { try change(recent, nil, "Wrong source", .root) }
        refused { try change(recent, folder, nil, .newFolder(" studio ")) }
        refused { try change(other, nil, nil, .folder(original)) }
        refused { try change(original, nil, "Dynamics", .folder(folder)) }
        try change(other, nil, nil, .folder(folder))
        try change(other, folder, nil, .root)
        // Even returning to the same arrangement must not revive the old edit.
        let staleOpen = try admits(folder, catalog.visit, recent)
        precondition(!staleOpen)
        refused {
            _ = try store.apply(.init(visit: catalog.visit, book: original, from: nil, title: "Stale",
                                      destination: .root), to: current) { catalog }
        }
        try change(original, nil, "Field notes", .root)
        let shelf = try store.read(catalog).shelf
        precondition(shelf.recent == recent && shelf.positions == catalog.positions)
        for item in catalog.items {
            let displayed = shelf.items.first { $0.id == item.id }!
            precondition(displayed.pageIDs == item.pageIDs)
            if item.id == other { precondition(displayed == item) }
            if item.id == original { precondition(displayed.title == "Field notes") }
            if item.id == recent { precondition(displayed.title == "Dynamics" && displayed.parentID == folder) }
        }
        print("PASS rename and file, move back, same UUIDs/pages, stale visits, owner loss, conflicts and replay")
    }
}
