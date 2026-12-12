import Foundation

/// Only catalog operations exposed by the folder destination picker.
public enum LibraryPlacement: Sendable {
    case create(LibraryItem.Kind, title: String)
    case move(UUID)
}

public enum PlacementError: Error, Equatable {
    case staleSnapshot, invalidPath
}

extension LibraryStore {
    /// Resolve the entire root-to-folder chain and commit in one actor turn.
    /// An empty chain means root. Never substitute root for an unknown folder.
    public func place(_ request: LibraryPlacement, in path: [UUID],
                      expecting displayed: LibrarySnapshot) throws -> LibraryOutcome {
        guard displayed == snapshot() else { throw PlacementError.staleSnapshot }
        let items = Dictionary(uniqueKeysWithValues: displayed.items.map { ($0.id, $0) })
        var parent: UUID?
        for id in path {
            guard let item = items[id], item.kind == .folder, item.parentID == parent else {
                throw PlacementError.invalidPath
            }
            parent = id
        }
        switch request {
        case let .create(kind, title):
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
                  name.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw LibraryError.invalidTitle
            }
            return try apply(.create(kind, title: name, parentID: parent))
        case let .move(id):
            return try apply(.move(id, parentID: parent))
        }
    }
}
