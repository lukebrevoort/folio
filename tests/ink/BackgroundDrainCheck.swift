import Foundation

enum DrainCheckError: Error { case assertion(String) }

func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw DrainCheckError.assertion(message) }
}

@main
struct BackgroundDrainCheck {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let ids = try await exercise(root)
        let reopened = try InkPages(directory: root)
        let a = try await reopened.open(ids[0])
        let b = try await reopened.open(ids[1])
        try check(a.archive == Data([12]) && a.revision > 1, "A reopens with the newer archive")
        try check(b.archive == Data([21]) && b.revision == 1, "B reopens with its own first revision")
        print("PASS expiration and retry preserve per-page revisions and committed bytes across reopen")
    }

    @MainActor static func exercise(_ root: URL) async throws -> [UUID] {
        let pages = try InkPages(directory: root)
        let first = try await pages.create(archive: Data([0]))
        let second = try await pages.create(archive: Data([0]))
        let ids = [first, second].sorted { $0.uuidString < $1.uuidString }
        let (a, b) = (ids[0], ids[1])
        _ = pages.replace(Data([11]), on: a)
        _ = pages.replace(Data([21]), on: b)

        let cancelled = Task { @MainActor in await pages.drainPending { true } }
        cancelled.cancel()
        let cancelledResult = await cancelled.value
        try check(cancelledResult.expired, "cancellation before entry is reported")
        try check(try stored(root, a).revision == 0 && stored(root, b).revision == 0, "cancellation leaves both disk revisions intact")

        var checks = 0
        let beforeCommit = await pages.drainPending {
            checks += 1
            return checks == 1
        }
        try check(beforeCommit.expired && beforeCommit.failedPageIDs.isEmpty, "expiration between preparation and commit")
        try check(try stored(root, a).revision == 0 && stored(root, b).revision == 0, "prepared but expired ticket does not replace either page")
        try check(Set(pages.pendingPageIDs) == Set(ids), "expiration retains both drafts")
        print("PASS cancellation before entry and expiration before commit preserve prior disk bytes")

        let afterAck = await pages.drainPending {
            if pages.snapshot(for: a)?.revision == 1 {
                _ = pages.replace(Data([12]), on: a)
                return false
            }
            return true
        }
        try check(afterAck.expired && afterAck.failedPageIDs.isEmpty, "expiration after A acknowledgement stops B")
        try check(try stored(root, a).ink == Data([11]) && stored(root, b).revision == 0, "only A's acknowledged revision reached disk")
        try check(pages.snapshot(for: a)?.archive == Data([12]) && Set(pages.pendingPageIDs) == Set(ids), "A's newer draft and B's draft remain pending")

        let path = pageURL(root, a)
        let held = root.appendingPathComponent("held-a")
        try FileManager.default.moveItem(at: path, to: held)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let partial = await pages.drainPending { true }
        try check(!partial.expired && partial.failedPageIDs == [a], "forced failure is scoped to A")
        try check(try stored(root, b).ink == Data([21]), "one failed page does not prevent another commit")
        try check(pages.pendingPageIDs == [a], "failed A remains pending after B acknowledges")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.moveItem(at: held, to: path)
        try check(try stored(root, a).ink == Data([11]), "forced write failure leaves the last commit intact")
        let retry = await pages.drainPending { true }
        try check(!retry.expired && retry.failedPageIDs.isEmpty && pages.pendingPageIDs.isEmpty, "retry commits remaining latest draft")
        return ids
    }

    static func pageURL(_ root: URL, _ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString).appendingPathExtension("folio-page")
    }

    static func stored(_ root: URL, _ id: UUID) throws -> StoredPage {
        try PropertyListDecoder().decode(StoredPage.self, from: Data(contentsOf: pageURL(root, id)))
    }
}
