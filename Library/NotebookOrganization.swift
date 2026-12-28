import Foundation

/// Library labels and placement only. The catalog remains authoritative for
/// membership, page order, saved positions, source packages and Continue.
/// Use on the main actor while the existing notebook owner's lock is held.
@MainActor
struct NotebookOrganization {
    enum Destination {
        case root
        case folder(UUID)
        case newFolder(String)
    }

    struct Edit {
        let visit, book: UUID
        let from: UUID?
        let title: String?
        let destination: Destination
    }

    struct FolderEdit {
        let visit: UUID
        let folder: UUID? // nil creates an empty root folder
        let title: String
    }

    struct FolderMove {
        let visit, id: UUID
        let title: String
        let parentID: UUID?
    }

    enum TrashAction: String {
        case trashNotebook, trashFolder, restoreNotebook, restoreFolder

        var expected: SavedShelf.Item.Kind {
            switch self {
            case .trashNotebook: return .notebook
            case .trashFolder: return .folder
            case .restoreNotebook: return .trashedNotebook
            case .restoreFolder: return .trashedFolder
            }
        }
    }

    struct TrashEdit {
        let visit, id: UUID
        let title: String
        let action: TrashAction
    }

    struct Snapshot {
        let shelf: SavedShelf
        fileprivate let owner: UUID
        fileprivate let catalog: SavedShelf
        fileprivate let layout: Layout
    }

    enum Failure: Error { case invalid, stale, conflict }

    fileprivate struct Layout: Codable, Equatable {
        struct Folder: Codable, Equatable {
            let id: UUID
            var title: String
            var parentID: UUID? = nil
        }
        struct Placement: Codable, Equatable {
            let title: String?
            let folder: UUID?
        }
        var generation: UUID?
        var folders = [Folder]()
        var books = [UUID: Placement]()

        // Keep original placements and folder order intact. No catalog,
        // source package, page archive or saved position is ever deleted.
        var trash = Set<UUID>()

        private enum Keys: String, CodingKey { case version, generation, folders, books, trash }

        init() {}

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: Keys.self)
            let version = try fields.decode(Int.self, forKey: .version)
            switch version {
            case 1 where !fields.contains(.trash), 3 where !fields.contains(.trash): break
            case 2, 3:
                let ids = try fields.decode([UUID].self, forKey: .trash)
                trash = Set(ids)
                guard !trash.isEmpty, trash.count == ids.count else { throw Failure.invalid }
            default: throw Failure.invalid
            }
            generation = try fields.decode(UUID.self, forKey: .generation)
            folders = try fields.decode([Folder].self, forKey: .folders)
            guard (version == 3) == folders.contains(where: { $0.parentID != nil }) else { throw Failure.invalid }
            // v1 stores alternating UUIDs and placements. Decoding straight
            // into a Dictionary silently drops all but the last duplicate.
            var entries = try fields.nestedUnkeyedContainer(forKey: .books)
            while !entries.isAtEnd {
                let id = try entries.decode(UUID.self)
                guard books[id] == nil else { throw Failure.invalid }
                books[id] = try entries.decode(Placement.self)
            }
        }

        func encode(to encoder: Encoder) throws {
            guard let generation else { throw Failure.invalid }
            var fields = encoder.container(keyedBy: Keys.self)
            // Older readers must never silently flatten a nested layout.
            let nested = folders.contains { $0.parentID != nil }
            try fields.encode(nested ? 3 : trash.isEmpty ? 1 : 2, forKey: .version)
            if !trash.isEmpty { try fields.encode(trash.sorted { $0.uuidString < $1.uuidString }, forKey: .trash) }
            try fields.encode(generation, forKey: .generation)
            try fields.encode(folders, forKey: .folders)
            var entries = fields.nestedUnkeyedContainer(forKey: .books)
            for (id, placement) in books {
                try entries.encode(id)
                try entries.encode(placement)
            }
        }
    }

    private let owner = UUID()
    private let file: URL
    private let maxBytes = 1024 * 1024

    init(root: URL) {
        file = root.appendingPathComponent("folio-library-layout.plist")
    }

    /// Do not silently reset or overwrite an unreadable or newer layout.
    func read(_ catalog: SavedShelf) throws -> Snapshot {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return try project(catalog, Layout())
        }
        guard data.count <= maxBytes else { throw Failure.invalid }
        let layout = try PropertyListDecoder().decode(Layout.self, from: data)
        return try project(catalog, layout)
    }

    func name(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !value.isEmpty, value.count <= 100, value.utf8.count <= 400,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.invalid }
        return value
    }

    private func project(_ catalog: SavedShelf, _ layout: Layout) throws -> Snapshot {
        // v1 decorates the flat catalog only. Never flatten a future native tree.
        guard catalog.isValid,
              catalog.items.allSatisfy({ $0.kind == .notebook && $0.parentID == nil }) else {
            throw Failure.invalid
        }
        var folders = Set<UUID>(), names = Set<String>()
        var items = [SavedShelf.Item]()
        // Two folder levels only. Even hidden children require a live root.
        let roots = Set(layout.folders.filter { $0.parentID == nil && !layout.trash.contains($0.id) }.map(\.id))
        for folder in layout.folders {
            guard folder.parentID.map(roots.contains) ?? true,
                  folders.insert(folder.id).inserted, try name(folder.title) == folder.title,
                  names.insert(folder.title.lowercased()).inserted else { throw Failure.invalid }
            items.append(.init(id: folder.id, parentID: folder.parentID, title: folder.title,
                               kind: layout.trash.contains(folder.id) ? .trashedFolder : .folder, pageIDs: []))
        }
        for (id, placement) in layout.books {
            guard !folders.contains(id), placement.folder.map({ folders.contains($0) && !layout.trash.contains($0) }) ?? true else { throw Failure.invalid }
            if let title = placement.title, try name(title) != title { throw Failure.invalid }
        }
        // Never surface a missing book from metadata. Keep its entry intact.
        for book in catalog.items {
            let placement = layout.books[book.id]
            let hidden = layout.trash.contains(book.id)
            items.append(.init(id: book.id, parentID: placement?.folder, title: placement?.title ?? book.title,
                               kind: hidden ? .trashedNotebook : .notebook, pageIDs: hidden ? [] : book.pageIDs))
        }
        let visible = catalog.positions.filter { !layout.trash.contains($0.notebookID) }
        let shelf = SavedShelf(visit: catalog.visit, items: items, positions: visible,
                               recent: catalog.recent, recoveryBook: catalog.recoveryBook)
        guard shelf.isValid else { throw Failure.invalid }
        return Snapshot(shelf: shelf, owner: owner, catalog: catalog, layout: layout)
    }

    /// A folder is a viewing location only. Neither a valid cover in an
    /// obsolete layout nor a current book in a different folder is enough.
    func permitsOpen(_ shown: Snapshot, current: SavedShelf, visit: UUID,
                     folder: UUID?, book: UUID, page: UUID) throws -> Bool {
        guard owner == shown.owner, current == shown.catalog, visit == shown.shelf.visit,
              shown.shelf.allows(folder: folder, book: book, page: page),
              current.allows(folder: nil, book: book, page: page) else { return false }
        return try read(current).layout == shown.layout
    }

    func apply(_ edit: TrashEdit, to shown: Snapshot, current: () -> SavedShelf?) throws -> Snapshot {
        guard owner == shown.owner, edit.visit == shown.shelf.visit,
              let item = shown.shelf.items.first(where: { $0.id == edit.id }),
              item.kind == edit.action.expected, item.title == edit.title,
              item.id != shown.catalog.recent, item.id != shown.catalog.recoveryBook,
              current() == shown.catalog else { throw Failure.stale }
        var next = shown.layout
        switch edit.action {
        case .trashFolder:
            // Also protect the original destination of a trashed or missing book.
            guard !next.folders.contains(where: { $0.parentID == item.id }),
                  !next.books.values.contains(where: { $0.folder == item.id }) else { throw Failure.conflict }
            next.trash.insert(item.id)
        case .trashNotebook:
            guard shown.catalog.positions.contains(where: { $0.notebookID == item.id && $0.reachable })
            else { throw Failure.invalid }
            next.trash.insert(item.id)
        case .restoreNotebook, .restoreFolder:
            guard next.trash.remove(item.id) != nil else { throw Failure.stale }
        }
        return try publish(next, replacing: shown, current: current)
    }

    func apply(_ edit: FolderMove, to shown: Snapshot, current: () -> SavedShelf?) throws -> Snapshot {
        var next = shown.layout
        guard owner == shown.owner, edit.visit == shown.shelf.visit, !next.trash.contains(edit.id),
              let index = next.folders.firstIndex(where: { $0.id == edit.id && $0.title == edit.title }),
              current() == shown.catalog else { throw Failure.stale }
        guard next.folders[index].parentID != edit.parentID else { throw Failure.conflict }
        // publish projects the whole graph before writing, checking destination,
        // depth, cycles and all original placements, including those in Trash.
        next.folders[index].parentID = edit.parentID
        return try publish(next, replacing: shown, current: current)
    }

    func apply(_ edit: FolderEdit, to shown: Snapshot, current: () -> SavedShelf?) throws -> Snapshot {
        guard owner == shown.owner, edit.visit == shown.shelf.visit,
              current() == shown.catalog else { throw Failure.stale }
        var next = shown.layout
        let label = try name(edit.title)
        if let id = edit.folder {
            guard !next.trash.contains(id), let index = next.folders.firstIndex(where: { $0.id == id }) else { throw Failure.stale }
            guard next.folders[index].title != label else { throw Failure.conflict }
            next.folders[index].title = label
        } else {
            next.folders.append(.init(id: UUID(), title: label))
        }
        return try publish(next, replacing: shown, current: current)
    }

    /// The owner supplies its current, settled, unadorned catalog on this
    /// visit. Nil means navigation, import or recovery owns the Library.
    func apply(_ edit: Edit, to shown: Snapshot, current: () -> SavedShelf?) throws -> Snapshot {
        guard owner == shown.owner, edit.visit == shown.shelf.visit,
              let book = shown.shelf.items.first(where: { $0.id == edit.book && $0.kind == .notebook }),
              book.parentID == edit.from,
              shown.shelf.positions.contains(where: { $0.notebookID == edit.book && $0.reachable }),
              current() == shown.catalog else {
            throw Failure.stale
        }
        var next = shown.layout
        let title = try edit.title.map(name) ?? book.title
        let destination: UUID?
        switch edit.destination {
        case .root:
            destination = nil
        case .folder(let id):
            guard !next.trash.contains(id), next.folders.contains(where: { $0.id == id }) else { throw Failure.stale }
            destination = id
        case .newFolder(let raw):
            let label = try name(raw)
            let folder = Layout.Folder(id: UUID(), title: label)
            next.folders.append(folder)
            destination = folder.id
        }
        guard title != book.title || destination != book.parentID,
              !shown.shelf.items.contains(where: {
                  $0.id != book.id && ($0.kind == .notebook || $0.kind == .trashedNotebook) && $0.parentID == destination &&
                      $0.title.lowercased() == title.lowercased()
              }) else { throw Failure.conflict }
        next.books[book.id] = .init(title: edit.title == nil ? next.books[book.id]?.title : title,
                                    folder: destination)
        return try publish(next, replacing: shown, current: current)
    }

    private func publish(_ layout: Layout, replacing shown: Snapshot,
                         current: () -> SavedShelf?) throws -> Snapshot {
        var next = layout
        guard Set(next.folders.map { $0.title.lowercased() }).count == next.folders.count else {
            throw Failure.conflict
        }
        next.generation = UUID()
        let source = shown.catalog
        let rotated = SavedShelf(visit: UUID(), items: source.items, positions: source.positions,
                                 recent: source.recent, recoveryBook: source.recoveryBook)
        let result = try project(rotated, next)
        let bytes = try PropertyListEncoder().encode(next)
        guard bytes.count <= maxBytes else { throw Failure.invalid }
        // Re-read after the last owner callback. A newer edit, even one
        // that restored the same names, retires this snapshot.
        guard current() == source, !Task.isCancelled,
              try read(source).layout == shown.layout else { throw Failure.stale }
        try bytes.write(to: file, options: .atomic)
        return result
    }
}
