import Foundation

/// Read-only projection of the owner's catalog and last confirmed positions.
/// The keys match the existing catalog state. A title never selects a notebook.
struct SavedShelf: Codable, Equatable {
    struct Item: Codable, Equatable {
        enum Kind: String, Codable { case notebook, folder, trashedNotebook, trashedFolder }
        let id: UUID
        let parentID: UUID?
        let title: String
        let kind: Kind
        let pageIDs: [UUID]
    }

    struct Position: Codable, Equatable {
        let notebookID, pageID: UUID
        let reachable: Bool
    }

    let visit: UUID
    let items: [Item]
    let positions: [Position]
    let recent: UUID?
    // Explicit fallback when the last opened package cannot be loaded.
    var recoveryBook: UUID? = nil

    /// Reject ambiguous page ownership and disconnected or cyclic folders.
    /// A missing position disables its own cover. Never infer a first page.
    var isValid: Bool {
        var rows = [UUID: Item]()
        var pages = Set<UUID>()
        for item in items {
            guard rows.updateValue(item, forKey: item.id) == nil,
                  item.kind == .notebook || item.pageIDs.isEmpty else { return false }
            for page in item.pageIDs where !pages.insert(page).inserted { return false }
        }
        for item in items {
            var parent = item.parentID
            var seen = Set<UUID>()
            while let id = parent {
                guard seen.insert(id).inserted, let folder = rows[id], folder.kind == .folder else { return false }
                parent = folder.parentID
            }
        }
        var books = Set<UUID>()
        for position in positions {
            guard books.insert(position.notebookID).inserted,
                  let row = rows[position.notebookID], row.kind == .notebook,
                  !position.reachable || row.pageIDs.contains(position.pageID) else { return false }
        }
        if let recoveryBook, !books.contains(recoveryBook) { return false }
        return recent.map(books.contains) ?? true
    }

    func allows(folder: UUID?, book: UUID, page: UUID) -> Bool {
        guard isValid, let row = items.first(where: { $0.id == book }), row.kind == .notebook,
              row.parentID == folder || (folder == nil && recent == book) else { return false }
        return positions.contains { $0.notebookID == book && $0.pageID == page && $0.reachable }
    }

    /// Exact option fields are present as null at the root and with no recent entry.
    var payload: [String: Any]? {
        guard isValid else { return nil }
        func optional(_ id: UUID?) -> Any {
            if let id { return id.uuidString }
            return NSNull()
        }
        let rows: [[String: Any]] = items.map {
            ["id": $0.id.uuidString, "title": $0.title, "kind": $0.kind.rawValue,
             "parentID": optional($0.parentID), "pageIDs": $0.pageIDs.map(\.uuidString)]
        }
        let history: [[String: Any]] = positions.map {
            ["notebookID": $0.notebookID.uuidString, "pageID": $0.pageID.uuidString, "reachable": $0.reachable]
        }
        return ["visit": visit.uuidString, "items": rows, "positions": history,
                "recent": optional(recent), "recoveryBook": optional(recoveryBook)]
    }
}
