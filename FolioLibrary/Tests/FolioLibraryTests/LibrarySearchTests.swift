import Foundation
import XCTest
@testable import FolioLibrary

final class LibrarySearchTests: XCTestCase {
    typealias Page = LibrarySearch.Page

    func testReadOnlyCatalogAndStaleRows() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(directory: root)
        let folder = try await store.apply(.create(.folder, title: "Études", parentID: nil)).itemID
        let book = try await store.apply(.create(.notebook, title: "Algebra", parentID: folder)).itemID
        let page = Page(notebook: book, id: UUID())
        let snapshot = try await store.apply(.appendPage(page.id, notebookID: book)).snapshot
        let file = root.appendingPathComponent("folio-library.plist")
        let ink = root.appendingPathComponent("fixture.folio-page")
        try Data([0, 1, 255]).write(to: ink)
        let files = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        let bytes = try Data(contentsOf: file)
        let search = LibrarySearch(snapshot: snapshot, titles: [page: "Café"], pinned: [page])
        let row = try XCTUnwrap(search.results("ALGEBRA cafe").first)
        XCTAssertEqual(row.label, "Open Café, Pinned · Page 1 · Études / Algebra")
        XCTAssertEqual(search.resolve(row.key), .page(page))
        XCTAssertEqual(search.resolve(search.results("etudes")[0].key), .folder(folder))
        XCTAssertEqual(search.resolve(search.results("algebra")[0].key), .notebook(book))
        do {
            try await store.apply(.rename(book, title: "  "))
            XCTFail("An invalid edit was accepted")
        } catch LibraryError.invalidTitle {}
        let retained = await store.snapshot()
        XCTAssertEqual(snapshot, retained)
        XCTAssertEqual(search.resolve(row.key), .page(page))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(try Data(contentsOf: ink), Data([0, 1, 255]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), files)

        let changed = try await store.apply(.rename(book, title: "Geometry")).snapshot
        let next = LibrarySearch(snapshot: changed, titles: [page: "Proof"])
        XCTAssertNil(next.resolve(row.key))
        let liveKey = try XCTUnwrap(next.results("proof").first?.key)
        XCTAssertNil(next.resolve(liveKey + "0"))
        XCTAssertNil(next.resolve("../invalid"))
        XCTAssertTrue(next.results("algebra").isEmpty)
        XCTAssertTrue(next.results("cafe").isEmpty)
        XCTAssertTrue(next.results("proof")[0].detail.contains("Geometry"))
        let deleted = LibrarySearch(snapshot: LibrarySnapshot(items: []), titles: [page: "Ghost"],
                                    pinned: [page], recent: [page])
        XCTAssertNil(deleted.resolve(row.key))
        XCTAssertTrue(deleted.results("").isEmpty && deleted.results("Ghost").isEmpty)
    }

    func testOrderAndMembership() {
        let book = UUID()
        let pages = (0..<5).map { _ in Page(notebook: book, id: UUID()) }
        let foreign = Page(notebook: UUID(), id: pages[0].id)
        let item = LibraryItem(id: book, kind: .notebook, title: "Lab", parentID: nil, pageIDs: pages.map(\.id))
        let search = LibrarySearch(snapshot: LibrarySnapshot(items: [item]),
            titles: [pages[0]: "My café", pages[1]: "Café noir", pages[2]: "Cafe\u{301}",
                     pages[3]: "Cafe", pages[4]: "   ", foreign: "Secret"],
            pinned: [foreign, pages[4], pages[4]], recent: [pages[1], pages[4], pages[0]])
        func ids(_ query: String) -> [LibrarySearch.Destination] {
            search.results(query).compactMap { search.resolve($0.key) }
        }
        XCTAssertEqual(ids("  "), [4,1,0].map { .page(pages[$0]) })
        XCTAssertEqual(ids("ＣＡＦＥ"), [2,3,1,0].map { .page(pages[$0]) })
        XCTAssertEqual(ids("NOIR café"), [.page(pages[1])])
        XCTAssertEqual(search.results("page 5").first?.title, "Page 5")
        XCTAssertTrue(ids("Secret").isEmpty)
        let reversed = LibraryItem(id: book, kind: .notebook, title: "Lab", parentID: nil,
                                   pageIDs: Array(item.pageIDs.reversed()))
        let reordered = LibrarySearch(snapshot: LibrarySnapshot(items: [reversed]), pinned: [pages[4]])
        XCTAssertEqual(reordered.results("").first?.title, "Page 1")
        XCTAssertEqual(reordered.resolve(reordered.results("")[0].key), .page(pages[4]))
        XCTAssertEqual(search.results("cafe", limit: 2).count, 2)
        XCTAssertTrue(search.results("lab", limit: -1).isEmpty)
    }

    func testSyntheticBudget() {
        let id = UUID()
        let pages = (0..<20_000).map { _ in Page(notebook: id, id: UUID()) }
        let titles = Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($1, "Résumé \($0 + 1)") })
        let item = LibraryItem(id: id, kind: .notebook, title: "Lab", parentID: nil, pageIDs: pages.map(\.id))
        let index = LibrarySearch(snapshot: LibrarySnapshot(items: [item]), titles: titles)
        var samples: [Double] = []
        for i in 0..<40 {
            let query = ["resume", "19999", "lab 14567", "absent"][i % 4]
            let start = DispatchTime.now().uptimeNanoseconds
            let hits = index.results(query)
            samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            XCTAssertEqual(hits.count, [30, 1, 1, 0][i % 4])
        }
        let p95 = samples.sorted()[37]
        print("20,000 pages, 40 warm queries, p95 ms", p95)
        if ProcessInfo.processInfo.environment["FOLIO_SEARCH_BUDGET"] == "1" {
            XCTAssertLessThan(p95, 50)
        }
    }
}
