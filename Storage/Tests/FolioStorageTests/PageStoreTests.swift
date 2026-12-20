import Foundation
import XCTest
import PencilKit
@testable import FolioStorage

final class PageStoreTests: XCTestCase {
    private var root: URL!
    private var pages: URL { root.appendingPathComponent("Pages") }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    func testLateA2AfterA3AndB1() async throws {
        let store = try PageStore(directory: pages)
        let a = try await store.create(ink: Data())
        let b = try await store.create(ink: Data())
        let a1 = try await store.prepare(page: a.id, ink: Data([1]))
        try await store.commit(a1)
        let a2 = try await store.prepare(page: a.id, ink: Data([2]))
        let a3 = try await store.prepare(page: a.id, ink: Data([3]))
        let b1 = try await store.prepare(page: b.id, ink: Data([9]))
        try await store.commit(a3)
        try await store.commit(b1)
        let accepted = try await store.commit(a2)
        let storedA = try await store.load(a.id)
        let storedB = try await store.load(b.id)
        XCTAssertFalse(accepted)
        XCTAssertEqual(storedA.ink, Data([3]))
        XCTAssertEqual(storedA.revision, 3)
        XCTAssertEqual(storedB.ink, Data([9]))
        XCTAssertEqual(storedB.revision, 1)
    }

    func testReopenPreservesEditableInkAndRejectsPriorSessionTicket() async throws {
        let point = PKStrokePoint(location: CGPoint(x: 12, y: 24), timeOffset: 0, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: 1)
        let stroke = PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: [point], creationDate: Date(timeIntervalSince1970: 100)))
        let ink = PKDrawing(strokes: [stroke]).dataRepresentation()
        let id: UUID
        let delayed: PendingPageSave
        do {
            let store = try PageStore(directory: pages)
            id = try await store.create(ink: Data()).id
            let edit = try await store.prepare(page: id, ink: ink)
            try await store.commit(edit)
            delayed = try await store.prepare(page: id, ink: Data([2]))
        }

        let reopened = try PageStore(directory: pages)
        let ids = try await reopened.pageIDs()
        let stored = try await reopened.load(id)
        XCTAssertEqual(ids, [id])
        XCTAssertEqual(stored.id, id)
        XCTAssertEqual(stored.revision, 1)
        XCTAssertEqual(stored.ink, ink)
        let restored = try PKDrawing(data: stored.ink)
        XCTAssertEqual(restored.strokes.count, 1)
        XCTAssertEqual(restored.strokes.first?.path.first?.location, point.location)
        let next = try await reopened.prepare(page: id, ink: Data([8]))
        try await reopened.commit(next)
        let accepted = try await reopened.commit(delayed)
        let latest = try await reopened.load(id)
        XCTAssertFalse(accepted)
        XCTAssertEqual(latest.revision, 2)
        XCTAssertEqual(latest.ink, Data([8]))
    }

    func testWriteFailurePreservesLastCommitAndAllowsRetry() async throws {
        let store = try PageStore(directory: pages)
        let original = try await store.create(ink: Data([1]))
        let save = try await store.prepare(page: original.id, ink: Data([2]))
        // A non-directory parent makes the atomic write fail even under privileged CI.
        let held = root.appendingPathComponent("Held")
        try FileManager.default.moveItem(at: pages, to: held)
        try Data().write(to: pages)
        do {
            try await store.commit(save)
            XCTFail("Write unexpectedly succeeded")
        } catch { XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain) }
        try FileManager.default.removeItem(at: pages)
        try FileManager.default.moveItem(at: held, to: pages)
        let previous = try await store.load(original.id)
        XCTAssertEqual(previous.ink, original.ink)
        XCTAssertEqual(previous.revision, 0)
        let accepted = try await store.commit(save)
        let updated = try await store.load(original.id)
        XCTAssertTrue(accepted)
        XCTAssertEqual(updated.ink, Data([2]))
        XCTAssertEqual(updated.revision, 1)
    }

    func testMismatchedRecordIsRefusedAndPreserved() async throws {
        let store = try PageStore(directory: pages)
        let a = try await store.create(ink: Data([1]))
        let b = try await store.create(ink: Data([2]))
        func url(_ id: UUID) -> URL { pages.appendingPathComponent(id.uuidString + ".folio-page") }
        let bytes = try Data(contentsOf: url(b.id))
        try bytes.write(to: url(a.id), options: .atomic)
        do {
            _ = try await store.load(a.id)
            XCTFail("Record from a different page was accepted")
        } catch PageStoreError.invalidRecord {}
        XCTAssertEqual(try Data(contentsOf: url(a.id)), bytes)
        let sibling = try await store.load(b.id)
        XCTAssertEqual(sibling.ink, Data([2]))
    }

    func testOnlyLatestEraseCanRetractEvenWhenRevisionAndInkRepeat() async throws {
        let store = try PageStore(directory: pages)
        let page = try await store.create(ink: Data([10, 20]))
        let file = pages.appendingPathComponent(page.id.uuidString + ".folio-page")
        let before = try Data(contentsOf: file)
        func erase() async throws -> EraseReceipt {
            try await store.saveErase(page: page.id, ink: Data([20]), replacing: page.ink,
                                      revision: page.revision, correcting: nil)
        }
        let first = try await erase()
        let restored = try await store.retractErase(first)
        XCTAssertEqual(restored, page.revision)
        XCTAssertEqual(try Data(contentsOf: file), before)
        let second = try await erase()
        XCTAssertEqual(first.revision, second.revision)
        do {
            _ = try await store.retractErase(first)
            XCTFail("A previous receipt retracted a different erase")
        } catch PageStoreError.invalidRecord {}
        let newer = try await store.prepare(page: page.id, ink: Data([20, 30]))
        do {
            _ = try await store.retractErase(second)
            XCTFail("A prepared edit lost its ticket")
        } catch PageStoreError.invalidRecord {}
        let accepted = try await store.commit(newer)
        XCTAssertTrue(accepted)
        let final = try await store.load(page.id)
        XCTAssertEqual(final.ink, Data([20, 30]))
    }

    func testSecondWriterRefused() async throws {
        let owner = try PageStore(directory: pages)
        XCTAssertThrowsError(try PageStore(directory: pages)) { error in
            guard case PageStoreError.alreadyOpen = error else { return XCTFail("Unexpected error: \(error)") }
        }
        let ids = try await owner.pageIDs()
        XCTAssertTrue(ids.isEmpty)
    }
}
