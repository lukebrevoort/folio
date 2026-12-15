import Foundation
#if os(iOS)
import PencilKit
import UIKit
#endif

/// One grid's committed previews. No file paths, editing cache or second writer.
@MainActor
struct PageThumbnails {
    struct Key: Hashable {
        let book: UUID
        let page: UUID
        let revision: UInt64
    }

    // Each window must fit even when every PNG reaches the per-tile limit.
    // Window changes use the existing writer queue and rotate the grid.
    static let imageLimit = 128 * 1024
    static let budget = 2 * 1024 * 1024
    static let capacity = budget / (4 * ((imageLimit + 2) / 3) + 22)
    let start: Int
    init(start: Int = 0) { self.start = start }

    private(set) var rows: [[String: Any]] = []
    private(set) var revisions: [UUID: UInt64] = [:]
    private var available: Set<Key> = []
    // The payload is sent as part of writingState. Limit the entire grid as
    // well as each image. Treat a refused render as unavailable, never blank.
    private var remaining = budget

    func contains(_ book: UUID, _ page: UUID, _ revision: UInt64) -> Bool {
        available.contains(Key(book: book, page: page, revision: revision))
    }

    mutating func append(book: UUID, page: UUID, stored: StoredPage?, paper: CGSize) {
        var row: [String: Any] = ["book": book.uuidString, "page": page.uuidString,
                                  "revision": "", "image": "", "blank": false]
        defer { rows.append(row) }
        guard let stored, stored.id == page else { return }
        let drawing: PKDrawing
        do { drawing = stored.ink.isEmpty ? PKDrawing() : try PKDrawing(data: stored.ink) }
        catch { return }
        if drawing.strokes.isEmpty {
            row["blank"] = true
        } else {
            let area = CGRect(origin: .zero, size: paper).union(drawing.bounds)
            guard (1...1_000_000).contains(area.width), (1...1_000_000).contains(area.height),
                  area.minX.isFinite, area.minY.isFinite, remaining > 0 else { return }
            let scale = min(144 / area.width, 180 / area.height)
            guard let data = drawing.image(from: area, scale: scale).pngData(),
                  !data.isEmpty, data.count <= Self.imageLimit else { return }
            let source = "data:image/png;base64," + data.base64EncodedString()
            guard source.utf8.count <= remaining else { return }
            remaining -= source.utf8.count
            row["image"] = source
        }
        row["revision"] = String(stored.revision)
        revisions[page] = stored.revision
        available.insert(Key(book: book, page: page, revision: stored.revision))
    }
}
