import Foundation
import XCTest
import FolioLibrary

final class LibraryStoreTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var directory: URL { root.appendingPathComponent("library") }
    private var file: URL { directory.appendingPathComponent("folio-library.plist") }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func reject(_ action: LibraryAction, in store: LibraryStore, as expected: LibraryError) async throws {
        let before = await store.snapshot()
        let bytes = try Data(contentsOf: file)
        do {
            try await store.apply(action)
            XCTFail("Accepted invalid action")
        } catch {
            XCTAssertEqual(error as? LibraryError, expected)
        }
        let after = await store.snapshot()
        XCTAssertEqual(after, before)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testOrderedPagesAndMovedTreeSurviveReopen() async throws {
        let expected: LibrarySnapshot
        do {
            let store = try LibraryStore(directory: directory)
            let empty = await store.snapshot()
            XCTAssertTrue(empty.items.isEmpty)
            let folder = try await store.apply(.create(.folder, title: "Notes", parentID: nil)).itemID
            let sub = try await store.apply(.create(.folder, title: "Work", parentID: nil)).itemID
            let book = try await store.apply(.create(.notebook, title: "Draft", parentID: nil)).itemID
            let other = try await store.apply(.create(.notebook, title: "Ideas", parentID: sub)).itemID
            let a = UUID(), b = UUID(), c = UUID()
            for page in [a, b, c] { try await store.apply(.appendPage(page, notebookID: book)) }
            try await store.apply(.reorderPage(a, notebookID: book, toIndex: 2))
            try await store.apply(.move(book, parentID: sub))
            try await store.apply(.move(sub, parentID: folder))
            let result = try await store.apply(.rename(book, title: "  Project  "))
            XCTAssertEqual(result.itemID, book)
            expected = result.snapshot
            XCTAssertEqual(expected.items.map(\.id), [folder, sub, book, other])
            XCTAssertEqual(expected.children(of: nil).map(\.id), [folder])
            XCTAssertEqual(expected.children(of: folder).map(\.id), [sub])
            let books = expected.children(of: sub)
            XCTAssertEqual(books.map(\.id), [book, other])
            XCTAssertEqual(books.map(\.title), ["Project", "Ideas"])
            XCTAssertEqual(books.map(\.pageIDs), [[b, c, a], []])
        }
        let reopened = try LibraryStore(directory: directory)
        let actual = await reopened.snapshot()
        XCTAssertEqual(actual, expected)
        let moved = try await reopened.apply(.move(expected.items[2].id, parentID: nil))
        XCTAssertEqual(moved.snapshot.children(of: nil).map(\.id), [expected.items[0].id, expected.items[2].id])
    }

    func testSiblingNamesAndInvalidTargets() async throws {
        let store = try LibraryStore(directory: directory)
        let folder = try await store.apply(.create(.folder, title: "A", parentID: nil)).itemID
        let book = try await store.apply(.create(.notebook, title: "B", parentID: nil)).itemID
        let nested = try await store.apply(.create(.notebook, title: "B", parentID: folder)).itemID
        try await reject(.create(.folder, title: " b ", parentID: nil), in: store, as: .duplicateTitle)
        try await reject(.rename(book, title: "a"), in: store, as: .duplicateTitle)
        try await reject(.move(nested, parentID: nil), in: store, as: .duplicateTitle)
        try await reject(.rename(folder, title: " \n"), in: store, as: .invalidTitle)
        try await reject(.rename(UUID(), title: "X"), in: store, as: .missingItem)
        try await reject(.move(folder, parentID: book), in: store, as: .invalidParent)
        try await reject(.create(.notebook, title: "C", parentID: UUID()), in: store, as: .invalidParent)
    }

    func testRefusesSelfAndDescendantCycles() async throws {
        let store = try LibraryStore(directory: directory)
        let a = try await store.apply(.create(.folder, title: "A", parentID: nil)).itemID
        let b = try await store.apply(.create(.folder, title: "B", parentID: a)).itemID
        let c = try await store.apply(.create(.folder, title: "C", parentID: b)).itemID
        try await reject(.move(a, parentID: a), in: store, as: .cycle)
        try await reject(.move(a, parentID: c), in: store, as: .cycle)
    }

    func testPageOwnershipAndBounds() async throws {
        let store = try LibraryStore(directory: directory)
        let a = try await store.apply(.create(.notebook, title: "A", parentID: nil)).itemID
        let b = try await store.apply(.create(.notebook, title: "B", parentID: nil)).itemID
        let f = try await store.apply(.create(.folder, title: "F", parentID: nil)).itemID
        let page = UUID()
        try await store.apply(.appendPage(page, notebookID: a))
        for id in [a, b] { try await reject(.appendPage(page, notebookID: id), in: store, as: .duplicatePage) }
        try await reject(.appendPage(UUID(), notebookID: f), in: store, as: .notNotebook)
        try await reject(.reorderPage(page, notebookID: b, toIndex: 0), in: store, as: .missingPage)
        for i in [-1, 1] {
            try await reject(.reorderPage(page, notebookID: a, toIndex: i), in: store, as: .invalidIndex)
        }
    }

    func testDiskFailureKeepsPreviousSnapshotAndAllowsRetry() async throws {
        let store = try LibraryStore(directory: directory)
        let first = try await store.apply(.create(.notebook, title: "A", parentID: nil))
        let bytes = try Data(contentsOf: file)
        let held = root.appendingPathComponent("held")
        try FileManager.default.moveItem(at: directory, to: held)
        try Data().write(to: directory)
        let unchanged = try await store.apply(.rename(first.itemID, title: " A "))
        XCTAssertEqual(unchanged, first)
        let action = LibraryAction.rename(first.itemID, title: "B")
        do {
            try await store.apply(action)
            XCTFail("Write should fail")
        } catch {
            XCTAssertEqual(error as? LibraryError, .writeFailed)
        }
        let current = await store.snapshot()
        XCTAssertEqual(current, first.snapshot)
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.moveItem(at: held, to: directory)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        let retry = try await store.apply(action)
        XCTAssertEqual(retry.snapshot.items.first?.title, "B")
        XCTAssertEqual(retry.itemID, first.itemID)
    }

    func testSecondWriterRefusedAndConcurrentActionsSerialized() async throws {
        let store = try LibraryStore(directory: directory)
        XCTAssertThrowsError(try LibraryStore(directory: directory)) {
            XCTAssertEqual($0 as? LibraryError, .alreadyOpen)
        }
        async let a = store.apply(.create(.folder, title: "A", parentID: nil))
        async let b = store.apply(.create(.folder, title: "B", parentID: nil))
        let ids = try await [a.itemID, b.itemID]
        let snapshot = await store.snapshot()
        XCTAssertEqual(Set(snapshot.items.map(\.id)), Set(ids))
        XCTAssertEqual(snapshot.items.count, 2)
    }

    func testBadCatalogsAreNeverReplaced() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let folder: [String: Any] = ["id": id, "kind": "folder", "title": "A", "pageIDs": []]
        let cases: [(Any, LibraryError)] = [
            (["format": 99, "items": []], .unsupportedFormat),
            (["format": 1, "items": [folder, folder]], .invalidCatalog),
            (["format": 1, "items": [folder.merging(["parentID": id]) { _, new in new }]], .cycle),
            ("broken", .invalidCatalog)
        ]
        for (value, expected) in cases {
            let bytes = try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
            try bytes.write(to: file)
            XCTAssertThrowsError(try LibraryStore(directory: directory)) {
                XCTAssertEqual($0 as? LibraryError, expected)
            }
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
    }

    func testDoesNotImportOrChangeExistingNotebookAndInk() async throws {
        let pages = directory.appendingPathComponent("folio-pages")
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        let index = directory.appendingPathComponent("folio-notebook.plist")
        let ink = pages.appendingPathComponent(UUID().uuidString + ".folio-page")
        try Data([1, 2]).write(to: index)
        try Data([3, 4]).write(to: ink)
        let store = try LibraryStore(directory: directory)
        let initial = await store.snapshot()
        XCTAssertTrue(initial.items.isEmpty)
        try await store.apply(.create(.notebook, title: "New", parentID: nil))
        XCTAssertEqual(try Data(contentsOf: index), Data([1, 2]))
        XCTAssertEqual(try Data(contentsOf: ink), Data([3, 4]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pages.path), [ink.lastPathComponent])
    }
}
