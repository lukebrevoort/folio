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
            let title: String
        }
        struct Placement: Codable, Equatable {
            let title: String?
            let folder: UUID?
        }
        let version: Int
        var generation: UUID?
        var folders: [Folder]
        var books: [UUID: Placement]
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
            return try project(catalog, Layout(version: 1, generation: nil, folders: [], books: [:]))
        }
        guard data.count <= maxBytes else { throw Failure.invalid }
        let layout = try PropertyListDecoder().decode(Layout.self, from: data)
        guard layout.generation != nil else { throw Failure.invalid }
        return try project(catalog, layout)
    }

    private func name(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !value.isEmpty, value.count <= 100, value.utf8.count <= 400,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.invalid }
        return value
    }

    private func project(_ catalog: SavedShelf, _ layout: Layout) throws -> Snapshot {
        // v1 decorates the flat catalog only. Never flatten a future native tree.
        guard layout.version == 1, catalog.isValid,
              catalog.items.allSatisfy({ $0.kind == .notebook && $0.parentID == nil }) else {
            throw Failure.invalid
        }
        var folders = Set<UUID>(), names = Set<String>()
        var items = [SavedShelf.Item]()
        for folder in layout.folders {
            guard folders.insert(folder.id).inserted, try name(folder.title) == folder.title,
                  names.insert(folder.title.lowercased()).inserted else { throw Failure.invalid }
            items.append(.init(id: folder.id, parentID: nil, title: folder.title, kind: .folder, pageIDs: []))
        }
        for (id, placement) in layout.books {
            guard !folders.contains(id), placement.folder.map(folders.contains) ?? true else { throw Failure.invalid }
            if let title = placement.title, try name(title) != title { throw Failure.invalid }
        }
        // Never surface a missing book from metadata. Keep its entry intact.
        for book in catalog.items {
            let placement = layout.books[book.id]
            items.append(.init(id: book.id, parentID: placement?.folder, title: placement?.title ?? book.title,
                               kind: .notebook, pageIDs: book.pageIDs))
        }
        let shelf = SavedShelf(visit: catalog.visit, items: items, positions: catalog.positions, recent: catalog.recent)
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
            guard next.folders.contains(where: { $0.id == id }) else { throw Failure.stale }
            destination = id
        case .newFolder(let raw):
            let label = try name(raw)
            guard !next.folders.contains(where: { $0.title.lowercased() == label.lowercased() }) else {
                throw Failure.conflict
            }
            let folder = Layout.Folder(id: UUID(), title: label)
            next.folders.append(folder)
            destination = folder.id
        }
        guard title != book.title || destination != book.parentID,
              !shown.shelf.items.contains(where: {
                  $0.id != book.id && $0.kind == .notebook && $0.parentID == destination &&
                      $0.title.lowercased() == title.lowercased()
              }) else { throw Failure.conflict }
        next.books[book.id] = .init(title: edit.title == nil ? next.books[book.id]?.title : title,
                                    folder: destination)
        next.generation = UUID()
        let source = shown.catalog
        let rotated = SavedShelf(visit: UUID(), items: source.items, positions: source.positions, recent: source.recent)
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
