import Foundation
import XCTest
import FolioLibrary
import FolioStorage
@testable import NotebookPages

final class CreationTests: XCTestCase {
    private let data = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var library: URL { data.appendingPathComponent("folio-library") }
    private let seed = Data([1, 2, 3])

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: data)
    }

    private func directory(_ id: UUID) -> URL { library.appendingPathComponent(id.uuidString) }
    private func file(_ t: PageCreation) -> URL {
        directory(t.notebookID).appendingPathComponent(t.pageID.uuidString + ".folio-page")
    }

    private func notebook(_ pages: NotebookPages, _ name: String = "Notes") async throws -> UUID {
        try await pages.apply(.create(.notebook, title: name, parentID: nil)).itemID
    }

    private func rejected<T>(_ error: PageCreationError, _ operation: @autoclosure () async throws -> T,
                             line: UInt = #line) async {
        do {
            _ = try await operation()
            XCTFail("unexpected success", line: line)
        } catch let failure {
            XCTAssertEqual(failure as? PageCreationError, error, line: line)
        }
    }

    func testReopenBeforeArchiveAndAfterCommit() async throws {
        let t: PageCreation
        do {
            let pages = try NotebookPages(appData: data)
            t = try await pages.reserve(in: notebook(pages))
            XCTAssertFalse(FileManager.default.fileExists(atPath: file(t).path))
        }
        do {
            let pages = try NotebookPages(appData: data)
            let resumed = try await pages.reserve(in: t.notebookID)
            XCTAssertEqual(resumed, t)
            let state = try await pages.finish(resumed, initialArchive: seed)
            XCTAssertEqual(state.items.first?.pageIDs, [t.pageID])
        }
        let pages = try NotebookPages(appData: data)
        let last = try await pages.lastCreation()
        XCTAssertEqual(last, t)
        let bytes = try Data(contentsOf: file(t))
        let state = try await pages.finish(t, initialArchive: Data())
        XCTAssertEqual(state.items.first?.pageIDs, [t.pageID])
        XCTAssertEqual(try Data(contentsOf: file(t)), bytes)
    }

    private func failAttachment(_ pages: NotebookPages, _ t: PageCreation) async throws {
        let catalog = library.appendingPathComponent("folio-library.plist")
        let held = data.appendingPathComponent("held")
        let fm = FileManager.default
        try fm.moveItem(at: catalog, to: held)
        try fm.createDirectory(at: catalog, withIntermediateDirectories: false)
        do {
            _ = try await pages.finish(t, initialArchive: seed)
            XCTFail("catalog write should fail")
        } catch {
            XCTAssertEqual(error as? LibraryError, .writeFailed)
        }
        try fm.removeItem(at: catalog)
        try fm.moveItem(at: held, to: catalog)
        let snapshot = await pages.snapshot()
        XCTAssertEqual(snapshot.items.first?.pageIDs, [])
    }

    func testInterruptedAttachmentAndInterruptedRetry() async throws {
        let t: PageCreation
        let bytes: Data
        do {
            let pages = try NotebookPages(appData: data)
            t = try await pages.reserve(in: notebook(pages))
            try await failAttachment(pages, t)
            bytes = try Data(contentsOf: file(t))
        }
        do {
            let pages = try NotebookPages(appData: data)
            let ticket = try await pages.lastCreation()
            XCTAssertEqual(ticket, t)
            await rejected(.archiveConflict, try await pages.finish(t, initialArchive: Data([9])))
            try await failAttachment(pages, t)
            XCTAssertEqual(try Data(contentsOf: file(t)), bytes)
        }
        let pages = try NotebookPages(appData: data)
        let state = try await pages.finish(t, initialArchive: seed)
        XCTAssertEqual(state.items.first?.pageIDs, [t.pageID])
        XCTAssertEqual(try Data(contentsOf: file(t)), bytes)
        let store = try PageStore(directory: directory(t.notebookID))
        let page = try await store.load(t.pageID)
        XCTAssertEqual(page.revision, 0)
        XCTAssertEqual(page.ink, seed)
    }

    func testStaleTicketWrongNotebookAndRawAppendRefused() async throws {
        let pages = try NotebookPages(appData: data)
        let a = try await notebook(pages, "A")
        let b = try await notebook(pages, "B")
        let folder = try await pages.apply(.create(.folder, title: "F", parentID: nil)).itemID
        await rejected(.invalidNotebook, try await pages.reserve(in: folder))
        await rejected(.invalidNotebook, try await pages.reserve(in: UUID()))
        let t = try await pages.reserve(in: a)
        let wrong = PageCreation(notebookID: b, pageID: t.pageID)
        let stale = PageCreation(notebookID: a, pageID: UUID())
        await rejected(.attachmentRequiresCreation, try await pages.apply(.appendPage(t.pageID, notebookID: b)))
        await rejected(.busy, try await pages.reserve(in: b))
        await rejected(.staleCreation, try await pages.finish(wrong, initialArchive: seed))
        await rejected(.staleCreation, try await pages.finish(stale, initialArchive: seed))
        _ = try await pages.finish(t, initialArchive: seed)
        await rejected(.wrongOwner, try await pages.finish(wrong, initialArchive: seed))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory(b).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(stale).path))
    }

    func testEditedPageIsNeverResetAndMissingPublishedPageIsNeverRecreated() async throws {
        let pages = try NotebookPages(appData: data)
        let t = try await pages.reserve(in: notebook(pages))
        _ = try await pages.finish(t, initialArchive: seed)
        do {
            let store = try PageStore(directory: directory(t.notebookID))
            let edit = try await store.prepare(page: t.pageID, ink: Data([7, 8]))
            let accepted = try await store.commit(edit)
            XCTAssertTrue(accepted)
        }
        let before = try Data(contentsOf: file(t))
        let second = try await pages.reserve(in: t.notebookID)
        let both = try await pages.finish(second, initialArchive: seed)
        let replay = try await pages.finish(t, initialArchive: seed)
        XCTAssertEqual(replay, both)
        XCTAssertEqual(replay.items.first?.pageIDs, [t.pageID, second.pageID])
        XCTAssertEqual(try Data(contentsOf: file(t)), before)
        try FileManager.default.moveItem(at: file(t), to: data.appendingPathComponent("held"))
        do {
            _ = try await pages.finish(t, initialArchive: seed)
            XCTFail("missing published page must fail")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileReadNoSuchFile)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(t).path))
    }

    func testExistingUnlistedPageAndDefaultNotebookStayIsolated() async throws {
        let pages = try NotebookPages(appData: data)
        let a = try await notebook(pages, "A")
        let b = try await notebook(pages, "B")
        let legacy = data.appendingPathComponent("folio-pages")
        let index = data.appendingPathComponent("folio-notebook.plist")
        try seed.write(to: index)
        let first = try await pages.reserve(in: a)
        let old = try PageStore(directory: legacy)
        _ = try await old.createIfMissing(id: first.pageID, ink: Data([99]))
        let oldFile = legacy.appendingPathComponent(file(first).lastPathComponent)
        let oldBytes = try Data(contentsOf: oldFile)
        let extra: StoredPage
        do {
            let store = try PageStore(directory: directory(a))
            extra = try await store.create(ink: Data([44]))
            let unrelated = PageCreation(notebookID: a, pageID: extra.id)
            await rejected(.staleCreation, try await pages.finish(unrelated, initialArchive: seed))
        }
        _ = try await pages.finish(first, initialArchive: seed)
        let second = try await pages.reserve(in: b)
        let state = try await pages.finish(second, initialArchive: Data([88]))
        XCTAssertEqual(state.items.map(\.pageIDs), [[first.pageID], [second.pageID]])
        let storeA = try PageStore(directory: directory(a))
        let storeB = try PageStore(directory: directory(b))
        let unlisted = try await storeA.load(extra.id)
        let idsB = try await storeB.pageIDs()
        XCTAssertEqual(unlisted.ink, extra.ink)
        XCTAssertEqual(idsB, [second.pageID])
        XCTAssertEqual(try Data(contentsOf: oldFile), oldBytes)
        XCTAssertEqual(try Data(contentsOf: index), seed)
    }

    func testSymlinkToDefaultAndCorruptReceiptFailClosed() async throws {
        let pages = try NotebookPages(appData: data)
        let id = try await notebook(pages)
        let legacy = data.appendingPathComponent("folio-pages")
        let fm = FileManager.default
        try fm.createDirectory(at: legacy, withIntermediateDirectories: false)
        try fm.createSymbolicLink(at: directory(id), withDestinationURL: legacy)
        await rejected(.unsafePath, try await pages.reserve(in: id))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: legacy.path), [])
        try fm.removeItem(at: directory(id))
        let t = try await pages.reserve(in: id)
        let receipt = library.appendingPathComponent("last-creation.plist")
        try seed.write(to: receipt)
        do {
            _ = try await pages.finish(t, initialArchive: seed)
            XCTFail("corrupt receipt must fail")
        } catch is DecodingError {}
        XCTAssertEqual(try Data(contentsOf: receipt), seed)
        XCTAssertFalse(fm.fileExists(atPath: file(t).path))
    }

    func testWriterContentionAndUnexpectedRevisionDoNotPublish() async throws {
        let pages = try NotebookPages(appData: data)
        let t = try await pages.reserve(in: notebook(pages))
        XCTAssertThrowsError(try LibraryStore(directory: library)) {
            XCTAssertEqual($0 as? LibraryError, .alreadyOpen)
        }
        do {
            let writer = try PageStore(directory: directory(t.notebookID))
            do {
                _ = try await pages.finish(t, initialArchive: seed)
                XCTFail("active writer must block creation")
            } catch PageStoreError.alreadyOpen {}
            _ = try await writer.createIfMissing(id: t.pageID, ink: seed)
            let edit = try await writer.prepare(page: t.pageID, ink: seed)
            try await writer.commit(edit)
        }
        let bytes = try Data(contentsOf: file(t))
        await rejected(.archiveConflict, try await pages.finish(t, initialArchive: seed))
        let state = await pages.snapshot()
        XCTAssertEqual(state.items.first?.pageIDs, [])
        XCTAssertEqual(try Data(contentsOf: file(t)), bytes)
    }

    private func checkLinks(at path: URL, targetBytes: Data,
                            attempt: () async throws -> Void) async throws {
        let fm = FileManager.default
        let outside = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: outside) }
        let target = outside.appendingPathComponent("fixture")
        let legacy = data.appendingPathComponent("folio-pages")
        try fm.createDirectory(at: legacy, withIntermediateDirectories: true)
        let ink = legacy.appendingPathComponent(UUID().uuidString + ".folio-page")
        let index = data.appendingPathComponent("folio-notebook.plist")
        try seed.write(to: ink)
        try Data([4, 5]).write(to: index)
        try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        for exists in [true, false] {
            if exists { try targetBytes.write(to: target) }
            try fm.createSymbolicLink(at: path, withDestinationURL: target)
            do {
                try await attempt()
                XCTFail("Accepted link at \(path.lastPathComponent), target exists = \(exists)")
            } catch {
                XCTAssertEqual(error as? PageCreationError, .unsafePath)
            }
            XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: path.path), target.path)
            if exists {
                XCTAssertEqual(try Data(contentsOf: target), targetBytes)
                try fm.removeItem(at: target)
            } else {
                XCTAssertFalse(fm.fileExists(atPath: target.path))
            }
            XCTAssertEqual(try Data(contentsOf: ink), seed)
            XCTAssertEqual(try Data(contentsOf: index), Data([4, 5]))
            try fm.removeItem(at: path)
        }
    }

    func testCatalogLinksRefusedBeforeOpeningLibrary() async throws {
        let catalog = try PropertyListSerialization.data(
            fromPropertyList: ["format": 1, "items": []] as [String: Any], format: .binary, options: 0)
        let path = library.appendingPathComponent("folio-library.plist")
        try await checkLinks(at: path, targetBytes: catalog) { _ = try NotebookPages(appData: self.data) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.appendingPathComponent(".folio-library.lock").path))
        try catalog.write(to: path)
        _ = try NotebookPages(appData: data)
        XCTAssertEqual(try Data(contentsOf: path), catalog)
    }

    func testLibraryLockLinksRefused() async throws {
        let path = library.appendingPathComponent(".folio-library.lock")
        try await checkLinks(at: path, targetBytes: seed) { _ = try NotebookPages(appData: self.data) }
        try seed.write(to: path)
        _ = try NotebookPages(appData: data)
        XCTAssertEqual(try Data(contentsOf: path), seed)
    }

    func testWriterLinksRefusedOnReserveAndFinish() async throws {
        let pages = try NotebookPages(appData: data)
        let id = try await notebook(pages)
        let path = directory(id).appendingPathComponent(".writer")
        try await checkLinks(at: path, targetBytes: seed) { _ = try await pages.reserve(in: id) }
        let last = try await pages.lastCreation()
        XCTAssertNil(last)
        try seed.write(to: path)
        let ticket = try await pages.reserve(in: id)
        XCTAssertEqual(try Data(contentsOf: path), seed)
        try FileManager.default.removeItem(at: path)
        try await checkLinks(at: path, targetBytes: seed) {
            _ = try await pages.finish(ticket, initialArchive: self.seed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file(ticket).path))
        let state = await pages.snapshot()
        XCTAssertEqual(state.items.first?.pageIDs, [])
        try seed.write(to: path)
        let published = try await pages.finish(ticket, initialArchive: seed)
        XCTAssertEqual(published.items.first?.pageIDs, [ticket.pageID])
        XCTAssertEqual(try Data(contentsOf: path), seed)
    }
}
