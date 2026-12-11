import Foundation

struct FolioEvidence: Equatable {
    let active: UUID
    let revision: UInt64
    let ink: Data

    private struct Index: Decodable {
        let order: [UUID]
        let active: UUID
        let pendingCreation: UUID?
    }

    private struct Page: Decodable {
        let format: Int
        let id: UUID
        let revision: UInt64
        let ink: Data
    }

    enum Invalid: Error { case index, page, missingCommit, reopenedMismatch, rendering }

    static func read(_ store: URL) throws -> Self {
        let decoder = PropertyListDecoder()
        let index = try decoder.decode(Index.self, from: Data(contentsOf:
            store.appendingPathComponent("folio-notebook.plist")))
        guard index.order == [index.active], index.pendingCreation == nil else { throw Invalid.index }
        let file = store.appendingPathComponent("folio-pages").appendingPathComponent(
            index.active.uuidString).appendingPathExtension("folio-page")
        let page = try decoder.decode(Page.self, from: Data(contentsOf: file))
        guard page.format == 1, page.id == index.active, !page.ink.isEmpty else { throw Invalid.page }
        return Self(active: page.id, revision: page.revision, ink: page.ink)
    }

    func requireCommit(after blank: Self, strokeCount: Int) throws {
        guard active == blank.active, revision > blank.revision, ink != blank.ink, strokeCount == 1
        else { throw Invalid.missingCommit }
    }

    func requireReopen(of saved: Self, strokeCount: Int) throws {
        guard self == saved, strokeCount == 1 else { throw Invalid.reopenedMismatch }
    }

    static func rendering(blank: [UInt8], drawn: [UInt8], reopened: [UInt8]) throws -> (Int, Int) {
        guard blank.count == drawn.count, drawn.count == reopened.count else { throw Invalid.rendering }
        // The synthetic pen is darker than blank paper. Count changed pixels only in
        // the expected stroke region and require their persistence after relaunch.
        let marked = blank.indices.filter { Int(blank[$0]) - Int(drawn[$0]) >= 20 }
        let restored = marked.filter { Int(blank[$0]) - Int(reopened[$0]) >= 20 }
        let reopenedCount = blank.indices.filter { Int(blank[$0]) - Int(reopened[$0]) >= 20 }.count
        guard marked.count >= 8, restored.count * 10 >= marked.count * 8,
              reopenedCount * 10 <= marked.count * 12 else { throw Invalid.rendering }
        return (marked.count, restored.count)
    }
}
