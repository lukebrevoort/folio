import Foundation
import XCTest
@testable import FolioLibrary

final class LibrarySearchProjectionTests: XCTestCase {
    typealias Page = LibrarySearch.Page
    typealias Destination = LibrarySearch.Destination

    func testCopiedTitleOutranksThirtyPrefixesWithoutChangingDisplayText() {
        let matches = (1...30).map {
            LibraryItem(id: UUID(), kind: .notebook, title: "Lab notes from Cafe \($0)", parentID: nil)
        }
        let prefix = LibraryItem(id: UUID(), kind: .folder, title: "Café   Laboratory", parentID: nil)
        let prefixes = (1...30).map {
            LibraryItem(id: UUID(), kind: .notebook, title: "Cafe Lab \($0)", parentID: nil)
        }
        let folder = LibraryItem(id: UUID(), kind: .folder, title: "Café\u{2003} Lab", parentID: nil)
        let page = Page(notebook: UUID(), id: UUID())
        let book = LibraryItem(id: page.notebook, kind: .notebook, title: "CAFE\t\tLab",
                               parentID: folder.id, pageIDs: [page.id])
        let title = "Cafe\u{301}  Ｌａｂ"
        let snapshot = LibrarySnapshot(items: matches + [prefix] + prefixes + [folder, book])
        let index = LibrarySearch(snapshot: snapshot, titles: [page: title])
        let expected: [Destination] = [.folder(folder.id), .notebook(book.id), .page(page), .folder(prefix.id)]
        for query in [folder.title, book.title, title, " cafe  lab "] {
            let rows = index.results(query)
            XCTAssertEqual(rows.count, 30)
            XCTAssertEqual(rows.prefix(4).compactMap { index.resolve($0.key) }, expected)
            XCTAssertEqual(rows.prefix(4).map(\.title), [folder.title, book.title, title, prefix.title])
            XCTAssertEqual(index.results(query, limit: 2), Array(rows.prefix(2)))
            let full = index.results(query, limit: 35)
            XCTAssertEqual(full.prefix(30), rows[...])
            XCTAssertEqual(full.last.flatMap { index.resolve($0.key) }, .notebook(matches[0].id))
        }
    }

    func testMovedAndMissingNotebooksKeepShortcutsScopedToTheirPages() throws {
        let north = LibraryItem(id: UUID(), kind: .folder, title: "North", parentID: nil)
        let south = LibraryItem(id: UUID(), kind: .folder, title: "South", parentID: nil)
        let studio = LibraryItem(id: UUID(), kind: .folder, title: "Studio", parentID: north.id)
        let pinned = Page(notebook: UUID(), id: UUID())
        let recent = Page(notebook: pinned.notebook, id: UUID())
        let other = Page(notebook: UUID(), id: UUID())
        let stale = Page(notebook: other.notebook, id: pinned.id)
        let peer = LibraryItem(id: other.notebook, kind: .notebook, title: "Field notes",
                               parentID: north.id, pageIDs: [other.id])
        func project(_ parent: UUID?, order: [UUID] = []) -> LibrarySearch {
            var items = [north, south, studio, peer]
            if let parent {
                items.append(LibraryItem(id: pinned.notebook, kind: .notebook, title: "Field notes",
                                         parentID: parent, pageIDs: order))
            }
            return LibrarySearch(snapshot: LibrarySnapshot(items: items),
                                 titles: [pinned: "Sketch", stale: "Ghost"],
                                 pinned: [stale, pinned, pinned], recent: [recent, pinned, other, recent, stale])
        }
        let initial = project(south.id, order: [pinned.id, recent.id])
        let old = try XCTUnwrap(initial.results("").first)
        XCTAssertEqual(old.detail, "Pinned · Page 1 · South / Field notes")

        let moved = project(studio.id, order: [pinned.id, recent.id])
        XCTAssertNil(moved.resolve(old.key))
        let current = try XCTUnwrap(moved.results("Sketch").first)
        XCTAssertEqual(moved.resolve(current.key), .page(pinned))
        XCTAssertEqual(current.detail, "Pinned · Page 1 · North / Studio / Field notes")
        XCTAssertEqual(moved.results("", limit: 1), [current])
        XCTAssertEqual(moved.results("notes ＰＡＧＥ １ sketch"), [current])

        let missing = project(nil)
        XCTAssertNil(missing.resolve(current.key))
        XCTAssertEqual(missing.results("").compactMap { missing.resolve($0.key) }, [.page(other)])
        XCTAssertTrue(missing.results("Sketch").isEmpty)
        XCTAssertTrue(missing.results("Ghost").isEmpty)
        XCTAssertEqual(missing.results("Field notes").compactMap { missing.resolve($0.key) },
                       [.notebook(peer.id), .page(other)])

        let restored = project(south.id, order: [recent.id, pinned.id])
        XCTAssertNil(restored.resolve(old.key))
        let rows = restored.results("  \n")
        XCTAssertEqual(rows.compactMap { restored.resolve($0.key) }, [.page(pinned), .page(recent), .page(other)])
        XCTAssertEqual(rows.map(\.detail), ["Pinned · Page 2 · South / Field notes",
                                            "Recent · South / Field notes", "Recent · North / Field notes"])
        XCTAssertEqual(rows.map(\.title), ["Sketch", "Page 1", "Page 1"])
        XCTAssertTrue(restored.results("page 1 sketch").isEmpty)
        XCTAssertEqual(restored.results("page 2 sketch"), Array(rows.prefix(1)))
    }

    func testSnapshotAndPageOrderBreakTiesAcrossRebuilds() {
        let books = (0..<100).map { number in
            LibraryItem(id: UUID(), kind: .notebook, title: "Log \(number)", parentID: nil,
                        pageIDs: (0..<50).map { _ in UUID() })
        }
        let matches = books.flatMap { book in
            [book.pageIDs[0], book.pageIDs[49]].map { Page(notebook: book.id, id: $0) }
        }
        let titles = Dictionary(uniqueKeysWithValues: matches.enumerated().map {
            ($1, $0.isMultiple(of: 2) ? "Field  notes" : "Ｆｉｅｌｄ notes")
        })
        let pins = Array(matches.suffix(12).reversed())
        let recent = Array(matches.prefix(24))
        let snapshot = LibrarySnapshot(items: books)
        for _ in 0..<3 {
            let index = LibrarySearch(snapshot: snapshot, titles: titles,
                                      pinned: pins + pins, recent: pins + recent)
            let hits = index.results("field notes").compactMap { index.resolve($0.key) }
            XCTAssertEqual(hits, matches.prefix(30).map(Destination.page))
            let shortcuts = index.results("").compactMap { index.resolve($0.key) }
            XCTAssertEqual(shortcuts, (pins + recent).prefix(30).map(Destination.page))
        }
    }
}
