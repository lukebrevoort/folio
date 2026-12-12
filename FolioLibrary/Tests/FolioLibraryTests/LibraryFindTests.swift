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

extension LibraryFindTests {
    @MainActor func testHandoff() async throws {
        typealias Source = LibraryFind.Source
        typealias Page = LibrarySearch.Page
        typealias Route = LibraryFind.Route
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(directory: root)
        let book = try await store.apply(.create(.notebook, title: "Atlas", parentID: nil)).itemID
        let page = Page(notebook: book, id: UUID())
        let other = Page(notebook: book, id: UUID())
        let foreign = Page(notebook: UUID(), id: page.id)
        try await store.apply(.appendPage(other.id, notebookID: book))
        let snapshot = try await store.apply(.appendPage(page.id, notebookID: book)).snapshot
        let index = LibrarySearch(snapshot: snapshot, pinned: [page])
        let find = LibraryFind(index: index)
        let ink = root.appendingPathComponent("synthetic.ink")
        try Data([0, 17, 255]).write(to: ink)
        let catalog = root.appendingPathComponent("folio-library.plist")
        let bytes = try Data(contentsOf: catalog)
        let session = UUID()
        let current = Source(page: other, session: session, revision: 7)
        let changed = [Source(page: other, session: UUID(), revision: 7),
                       Source(page: other, session: session, revision: 8),
                       Source(page: page, session: session, revision: 7),
                       Source(page: Page(notebook: UUID(), id: other.id), session: session, revision: 7)]
        @MainActor func prepare(_ returning: Bool) throws -> LibraryFind.Ticket {
            if returning {
                return try XCTUnwrap(find.prepareReturn(from: current, current: current, save: .settled))
            }
            let reply = find.begin("", source: current).run()
            XCTAssertTrue(find.accept(reply))
            let key = try XCTUnwrap(reply.rows.first?.key)
            XCTAssertNil(find.preparePage(key, request: reply.id, source: changed[0], save: .settled))
            return try XCTUnwrap(find.preparePage(key, request: reply.id, source: current, save: .settled))
        }
        for returning in [true, false] {
            let expected: Route = returning ? .library : .writer(page)
            for save: LibraryFind.Save in [.failed, .unknown, .pending] {
                XCTAssertNil(find.prepareReturn(from: current, current: current, save: save))
                let ticket = try prepare(returning)
                await Task.yield()
                XCTAssertNil(find.finish(ticket, completion: ticket.id, actual: expected, current: current, save: save))
                XCTAssertNil(find.finish(ticket, completion: ticket.id, actual: expected, current: current, save: .settled))
            }
            for stale in changed {
                XCTAssertNil(find.prepareReturn(from: stale, current: current, save: .settled))
                let ticket = try prepare(returning)
                await Task.yield()
                XCTAssertNil(find.finish(ticket, completion: ticket.id, actual: expected, current: stale, save: .settled))
            }
            for wrong: Route? in [nil, .writer(other), .writer(foreign)] {
                let ticket = try prepare(returning)
                XCTAssertNil(find.finish(ticket, completion: ticket.id, actual: wrong, current: current, save: .settled))
            }
            let old = try prepare(returning)
            find.replace(index)
            let ticket = try prepare(returning)
            await Task.yield()
            XCTAssertNil(find.finish(old, completion: old.id, actual: expected, current: current, save: .settled))
            XCTAssertNil(find.finish(ticket, completion: old.id, actual: expected, current: current, save: .settled))
            XCTAssertEqual(find.finish(ticket, completion: ticket.id, actual: expected, current: current, save: .settled), expected)
            XCTAssertNil(find.finish(ticket, completion: ticket.id, actual: expected, current: current, save: .settled))
        }
        XCTAssertEqual(try Data(contentsOf: catalog), bytes)
        XCTAssertEqual(try Data(contentsOf: ink), Data([0, 17, 255]))
    }
}
