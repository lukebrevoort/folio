import Foundation

/// Synthetic page coordinates in whole points, measured from the top left.
struct OverlayPage: Equatable {
    let id: UUID
    let width, height: Int
}

struct OverlayItem: Codable, Equatable, Identifiable {
    enum Content: Codable, Equatable {
        case text(String)
        case rectangle
    }

    let id: UUID
    let pageID: UUID
    let x, y, width, height: Int
    let content: Content

    func fits(_ page: OverlayPage) -> Bool {
        // Bound the size before subtraction. Even Int.max input cannot overflow.
        width > 0 && height > 0 && width <= page.width && height <= page.height
            && x >= 0 && y >= 0 && x <= page.width - width && y <= page.height - height
    }
}

struct OverlaySnapshot: Codable, Equatable {
    let pageID: UUID
    let items: [OverlayItem]
}

enum OverlayError: Error {
    case invalidPage, wrongPage, duplicateID, outsidePage
}

/// The caller supplies the trusted page identity and dimensions on each open.
/// Only the ordered overlay is serialized. Undo belongs to this session.
struct PageOverlay {
    let page: OverlayPage
    private(set) var snapshot: OverlaySnapshot
    private var previous: OverlaySnapshot?

    init(page: OverlayPage, reopening data: Data? = nil) throws {
        guard page.width > 0, page.height > 0 else { throw OverlayError.invalidPage }
        self.page = page
        snapshot = OverlaySnapshot(pageID: page.id, items: [])
        if let data {
            let saved = try JSONDecoder().decode(OverlaySnapshot.self, from: data)
            try validate(saved)
            snapshot = saved
        }
    }

    private func validate(_ candidate: OverlaySnapshot) throws {
        guard candidate.pageID == page.id else { throw OverlayError.wrongPage }
        var ids = Set<UUID>()
        for item in candidate.items {
            guard item.pageID == page.id else { throw OverlayError.wrongPage }
            guard ids.insert(item.id).inserted else { throw OverlayError.duplicateID }
            guard item.fits(page) else { throw OverlayError.outsidePage }
        }
    }

    mutating func restore(_ candidate: OverlaySnapshot) throws {
        try validate(candidate)
        guard candidate != snapshot else { return }
        previous = snapshot
        snapshot = candidate
    }

    mutating func remove(id: UUID) throws {
        try restore(OverlaySnapshot(pageID: page.id, items: snapshot.items.filter { $0.id != id }))
    }

    mutating func undo() -> Bool {
        guard let previous else { return false }
        snapshot = previous
        self.previous = nil
        return true
    }
}
