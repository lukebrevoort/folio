import Foundation
import XCTest
import FolioLibrary

final class StaleRenameTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: URL { directory.appendingPathComponent("folio-library.plist") }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func refuse<E: Error & Equatable>(_ reason: E, _ store: LibraryStore, _ id: UUID,
                                              in path: [UUID], expecting displayed: LibrarySnapshot,
                                              title: String = "Journal", line: UInt = #line) async throws {
        let before = await store.snapshot()
        let bytes = try Data(contentsOf: file)
        do {
            _ = try await store.rename(id, title: title, in: path, expecting: displayed)
            XCTFail("Unexpected rename", line: line)
        } catch {
            XCTAssertEqual(error as? E, reason, line: line)
        }
        let after = await store.snapshot()
        XCTAssertEqual(after, before, line: line)
        XCTAssertEqual(try Data(contentsOf: file), bytes, line: line)
    }

    func testMovedBookAndSameTitleReplacementKeepTheirIdentities() async throws {
        let expected: LibrarySnapshot
        let pages = [UUID(), UUID()]
        do {
            let store = try LibraryStore(directory: directory)
            let a = try await store.apply(.create(.folder, title: "A", parentID: nil)).itemID
            let b = try await store.apply(.create(.folder, title: "B", parentID: nil)).itemID
            let book = try await store.apply(.create(.notebook, title: "Notes", parentID: a)).itemID
            for page in pages { try await store.apply(.appendPage(page, notebookID: book)) }
            let old = await store.snapshot()
            let moved = try await store.place(.move(book), in: [b], expecting: old)
            let other = try await store.place(.create(.notebook, title: "Notes"),
                                              in: [a], expecting: moved.snapshot)
            XCTAssertNotEqual(book, other.itemID)
            try await refuse(PlacementError.staleSnapshot, store, book, in: [a], expecting: old)
            // The book and its path still match the moved snapshot. Only folder A changed.
            try await refuse(PlacementError.staleSnapshot, store, book, in: [b], expecting: moved.snapshot)
            try await refuse(PlacementError.invalidPath, store, book, in: [a], expecting: other.snapshot)

            let renamed = try await store.rename(book, title: " Journal ", in: [b], expecting: other.snapshot)
            XCTAssertEqual(renamed.itemID, book)
            XCTAssertEqual(renamed.snapshot.children(of: a), other.snapshot.children(of: a))
            XCTAssertEqual(renamed.snapshot.children(of: a).map(\.id), [other.itemID])
            XCTAssertEqual(renamed.snapshot.children(of: b).map(\.title), ["Journal"])
            let folder = try await store.rename(b, title: "Archive", in: [], expecting: renamed.snapshot)
            XCTAssertEqual(folder.itemID, b)
            expected = folder.snapshot
            XCTAssertEqual(expected.items.map(\.id), [a, b, book, other.itemID])
            XCTAssertEqual(expected.items.map(\.title), ["A", "Archive", "Journal", "Notes"])
            XCTAssertEqual(expected.children(of: b).map(\.id), [book])
            XCTAssertEqual(expected.children(of: b).map(\.pageIDs), [pages])
        }
        let reopened = try LibraryStore(directory: directory)
        let persisted = await reopened.snapshot()
        XCTAssertEqual(persisted, expected)
    }

    func testRenameRequiresFullSourceChainAndValidSiblingName() async throws {
        let store = try LibraryStore(directory: directory)
        let a = try await store.apply(.create(.folder, title: "A", parentID: nil)).itemID
        let b = try await store.apply(.create(.folder, title: "B", parentID: a)).itemID
        let book = try await store.apply(.create(.notebook, title: "Notes", parentID: b)).itemID
        let state = try await store.apply(.create(.folder, title: "Ideas", parentID: b)).snapshot
        for path in [[], [a], [b], [b, a], [a, a, b], [UUID(), b], [a, b, book]] {
            try await refuse(PlacementError.invalidPath, store, book, in: path, expecting: state)
        }
        try await refuse(LibraryError.missingItem, store, UUID(), in: [], expecting: state)
        for title in [" ", ".", " .. ", "a/b", "a\\b", "a\0b"] {
            try await refuse(LibraryError.invalidTitle, store, book, in: [a, b], expecting: state, title: title)
        }
        try await refuse(LibraryError.duplicateTitle, store, book, in: [a, b], expecting: state, title: " ideas ")
        let valid = try await store.rename(book, title: "Journal", in: [a, b], expecting: state)
        XCTAssertEqual(valid.snapshot.children(of: b).map(\.title), ["Journal", "Ideas"])
    }
}
