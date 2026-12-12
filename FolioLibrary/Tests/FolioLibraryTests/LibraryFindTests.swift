import Foundation
import XCTest
@testable import FolioLibrary

final class LibraryFindTests: XCTestCase {
    @MainActor func testIdentityAndSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(directory: root)
        let book = try await store.apply(.create(.notebook, title: "Atlas", parentID: nil)).itemID
        let page = LibrarySearch.Page(notebook: book, id: UUID())
        let snapshot = try await store.apply(.appendPage(page.id, notebookID: book)).snapshot
        let file = root.appendingPathComponent("folio-library.plist")
        let bytes = try Data(contentsOf: file)
        let index = LibrarySearch(snapshot: snapshot, pinned: [page])
        let find = LibraryFind(index: index)
        let old = find.begin("").run()
        let other = find.begin("Atlas").run()
        let live = find.begin("").run()
        let key = try XCTUnwrap(live.rows.first?.key)
        XCTAssertFalse(find.accept(old))
        XCTAssertFalse(find.accept(other))
        XCTAssertTrue(find.accept(live))
        XCTAssertFalse(find.accept(live))
        XCTAssertNil(find.take(key, request: old.id, save: .settled))
        XCTAssertEqual(find.take(key, request: live.id, save: .settled), .page(page))
        XCTAssertNil(find.take(key, request: live.id, save: .settled))
        for state: LibraryFind.Save in [.pending, .unknown, .failed] {
            let reply = find.begin("").run()
            XCTAssertTrue(find.accept(reply))
            XCTAssertNil(find.take(key, request: reply.id, save: state))
            XCTAssertNil(find.take(key, request: reply.id, save: .settled))
        }
        let empty = find.begin("absent").run()
        XCTAssertTrue(find.accept(empty))
        XCTAssertNil(find.take(key, request: empty.id, save: .settled))
        let stale = find.begin("").run()
        find.replace(LibrarySearch(snapshot: snapshot, pinned: [page]))
        XCTAssertFalse(find.accept(stale))
        let fresh = find.begin("").run()
        XCTAssertTrue(find.accept(fresh))
        XCTAssertNil(find.take(key, request: fresh.id, save: .settled))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
