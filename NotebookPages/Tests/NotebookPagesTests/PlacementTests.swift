import Foundation
import XCTest
import FolioLibrary
import NotebookPages

final class PlacementTests: XCTestCase {
    private let fm = FileManager.default
    private let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var root: URL { data.appendingPathComponent("folio-library") }
    private var catalog: URL { root.appendingPathComponent("folio-library.plist") }

    override func tearDownWithError() throws {
        try fm.removeItem(at: data)
    }

    private func refuse<E: Error & Equatable>(_ reason: E, _ pages: NotebookPages,
                                              _ request: LibraryPlacement, _ path: [UUID],
                                              displayed: LibrarySnapshot? = nil,
                                              line: UInt = #line) async throws {
        let state = await pages.snapshot()
        let bytes = try Data(contentsOf: catalog)
        do {
            _ = try await pages.place(request, in: path, expecting: displayed ?? state)
            XCTFail("Unexpected placement", line: line)
        } catch {
            XCTAssertEqual(error as? E, reason, line: line)
        }
        let after = await pages.snapshot()
        XCTAssertEqual(after, state, line: line)
        XCTAssertEqual(try Data(contentsOf: catalog), bytes, line: line)
    }

    func testNestedPlacementAndReopenPreserveLegacyAndPublishedInk() async throws {
        let legacy = data.appendingPathComponent("folio-pages")
        try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        let index = data.appendingPathComponent("folio-notebook.plist")
        let file = legacy.appendingPathComponent(UUID().uuidString + ".folio-page")
        try Data([1, 2]).write(to: index)
        try Data([3, 4]).write(to: file)
        let expected: LibrarySnapshot
        let archive: URL
        let bytes: Data
        do {
            let pages = try NotebookPages(appData: data)
            let empty = await pages.snapshot()
            XCTAssertTrue(empty.items.isEmpty)
            let a = try await pages.place(.create(.folder, title: " A "), in: [], expecting: empty)
            let b = try await pages.place(.create(.folder, title: "B"), in: [], expecting: a.snapshot)
            let sub = try await pages.place(.create(.folder, title: "Sub"), in: [a.itemID], expecting: b.snapshot)
            let book = try await pages.place(.create(.notebook, title: "Notes"),
                                             in: [a.itemID, sub.itemID], expecting: sub.snapshot)
            let ticket = try await pages.reserve(in: book.itemID)
            let attached = try await pages.finish(ticket, initialArchive: Data([5, 6]))
            archive = root.appendingPathComponent(book.itemID.uuidString)
                .appendingPathComponent(ticket.pageID.uuidString + ".folio-page")
            bytes = try Data(contentsOf: archive)
            let moved = try await pages.place(.move(sub.itemID), in: [b.itemID], expecting: attached)
            XCTAssertEqual(moved.snapshot.children(of: sub.itemID).first?.id, book.itemID)
            let out = try await pages.place(.move(book.itemID), in: [a.itemID], expecting: moved.snapshot)
            let back = try await pages.place(.move(book.itemID), in: [], expecting: out.snapshot)
            expected = back.snapshot
            XCTAssertEqual(expected.children(of: nil).map(\.title), ["A", "B", "Notes"])
            XCTAssertEqual(expected.children(of: b.itemID).map(\.id), [sub.itemID])
            XCTAssertEqual(expected.items.last?.pageIDs, [ticket.pageID])
            XCTAssertEqual(expected.items.map(\.id), attached.items.map(\.id))
        }
        let reopened = try NotebookPages(appData: data)
        let actual = await reopened.snapshot()
        XCTAssertEqual(actual, expected)
        XCTAssertEqual(try Data(contentsOf: archive), bytes)
        XCTAssertEqual(try Data(contentsOf: index), Data([1, 2]))
        XCTAssertEqual(try Data(contentsOf: file), Data([3, 4]))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: legacy.path), [file.lastPathComponent])
    }

    func testInvalidPathsCollisionsAndStaleMovesNeverPublish() async throws {
        let pages = try NotebookPages(appData: data)
        let a = try await pages.apply(.create(.folder, title: "A", parentID: nil)).itemID
        let b = try await pages.apply(.create(.folder, title: "B", parentID: a)).itemID
        let book = try await pages.apply(.create(.notebook, title: "B", parentID: nil))
        let create = LibraryPlacement.create(.notebook, title: "Notes")
        for path in [[UUID()], [b], [b, a], [a, a], [book.itemID]] {
            try await refuse(PlacementError.invalidPath, pages, create, path)
        }
        for name in [" ", ".", " .. ", "a/b", "a\\b", "a\0b"] {
            try await refuse(LibraryError.invalidTitle, pages, .create(.folder, title: name), [])
        }
        try await refuse(LibraryError.duplicateTitle, pages, .create(.notebook, title: " b "), [a])
        try await refuse(LibraryError.duplicateTitle, pages, .move(book.itemID), [a])
        try await refuse(LibraryError.cycle, pages, .move(a), [a, b])
        try await refuse(LibraryError.missingItem, pages, .move(UUID()), [])
        _ = try await pages.place(.move(book.itemID), in: [a, b], expecting: book.snapshot)
        try await refuse(PlacementError.staleSnapshot, pages, .move(book.itemID), [], displayed: book.snapshot)
    }

    func testConcurrentCreatesCommitOnce() async throws {
        let pages = try NotebookPages(appData: data)
        let before = await pages.snapshot()
        let wins = try await withThrowingTaskGroup(of: Int.self) { group in
            for i in 0..<8 {
                group.addTask {
                    do {
                        _ = try await pages.place(.create(.folder, title: "Folder \(i)"), in: [], expecting: before)
                        return 1
                    } catch PlacementError.staleSnapshot { return 0 }
                }
            }
            var count = 0
            for try await result in group { count += result }
            return count
        }
        XCTAssertEqual(wins, 1)
        let after = await pages.snapshot()
        XCTAssertEqual(after.items.count, 1)
    }

    func testFailedCreateAndMovePreserveSnapshotForRetry() async throws {
        let previous: LibrarySnapshot
        do {
            let pages = try NotebookPages(appData: data)
            let folder = try await pages.apply(.create(.folder, title: "A", parentID: nil))
            let book = try await pages.apply(.create(.notebook, title: "B", parentID: nil))
            previous = book.snapshot
            let held = data.appendingPathComponent("held")
            try fm.moveItem(at: catalog, to: held)
            try fm.createDirectory(at: catalog, withIntermediateDirectories: false)
            for request in [LibraryPlacement.create(.folder, title: "C"), .move(book.itemID)] {
                do {
                    _ = try await pages.place(request, in: [folder.itemID], expecting: previous)
                    XCTFail("Write should fail")
                } catch {
                    XCTAssertEqual(error as? LibraryError, .writeFailed)
                }
                let state = await pages.snapshot()
                XCTAssertEqual(state, previous)
            }
            try fm.removeItem(at: catalog)
            try fm.moveItem(at: held, to: catalog)
        }
        let reopened = try NotebookPages(appData: data)
        let state = await reopened.snapshot()
        XCTAssertEqual(state, previous)
        let retry = try await reopened.place(.move(state.items[1].id), in: [state.items[0].id], expecting: previous)
        XCTAssertEqual(retry.snapshot.children(of: state.items[0].id).first?.id, state.items[1].id)
    }
}
