import Foundation

private final class Starts: @unchecked Sendable {
    private let lock = NSLock()
    private var ids = [UUID]()
    func record(_ id: UUID) { lock.withLock { ids.append(id) } }
    var values: [UUID] { lock.withLock { ids } }
}

@main
struct SchedulingCheck {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let writer = try InkNotebook(directory: root)
        var ids = [UUID]()
        for i in 0..<100 {
            try await writer.create(blank: Data([UInt8(i)]))
            ids.append(writer.active!)
        }
        let active = ids[98]
        try writer.select(active)
        let turns = try OriginalPageTurns(originalID: WriterNavigation.originalID(writer), writer: writer)
        var book = try ThumbnailBook(ordinary: turns, paper: CGSize(width: 300, height: 400))
        var source = NotebookRoutes.Page(book: book.id, pageID: active, session: book.session,
                                        order: ids, revision: writer.pages.snapshot(for: active)!.revision)
        func files() throws -> [Data] {
            try ids.map { try Data(contentsOf: root.appendingPathComponent("folio-pages/\($0.uuidString).folio-page")) }
        }
        let before = try files()
        let queue = ThumbnailScheduler(source: source, book: book)!
        let starts = Starts()
        var rendered = [UUID: UInt8]()
        func bind(_ id: UUID) -> UUID {
            queue.bind(id, slot: ThumbnailSlot(), current: { book }, draw: { request, bytes in
                starts.record(request.page)
                return bytes.first!
            }, display: { rendered[id] = $0 })!
        }
        for id in ids { _ = bind(id) }
        await queue.waitForIdle()
        precondition(starts.values.isEmpty)
        queue.update(scrollTop: 1320, clientHeight: 188, columns: 6)
        await queue.waitForIdle()
        precondition(starts.values == [98,97,99,96,95,94,93,92,91,90].map { ids[$0] })
        precondition(rendered[active] == 98 && rendered.count == 10)
        queue.update(visible: Set(ids.prefix(3)))
        let old = bind(ids[1])
        _ = bind(ids[1])
        queue.release(ids[1], id: old)
        await queue.waitForIdle()
        precondition(rendered == [ids[0]:0, ids[1]:1, ids[2]:2])
        precondition(starts.values.count == 13)
        precondition(Array(starts.values.suffix(3)) == Array(ids.prefix(3)))
        queue.update(visible: Set(ids.prefix(3)))
        await queue.waitForIdle()
        precondition(starts.values.count == 13)
        // A jump from the end to the top must not start at the last visible row.
        queue.update(visible: [])
        queue.update(scrollTop: 0, clientHeight: 188, columns: 6)
        await queue.waitForIdle()
        precondition(Array(starts.values.dropFirst(13)) == Array(ids.prefix(18)))
        queue.update(scrollTop: 1320, clientHeight: 188, columns: 6)
        await queue.waitForIdle()
        precondition(Array(starts.values.dropFirst(31)) == Array(starts.values.prefix(10)))
        queue.update(visible: [])
        precondition(rendered.isEmpty)
        queue.retire()
        print("PASS visible priority, scroll, stable window, reuse and close")

        func delayed(_ change: (ThumbnailScheduler) async throws -> Void) async throws {
            let scheduler = ThumbnailScheduler(source: source, book: book)!
            let began = DispatchSemaphore(value: 0), resume = DispatchSemaphore(value: 0)
            let log = Starts()
            for id in ids {
                let token = scheduler.bind(id, slot: ThumbnailSlot(), current: { book }, draw: { req, _ in
                    log.record(req.page)
                    began.signal()
                    precondition(resume.wait(timeout: .now()+10) == .success)
                    return req.page
                }, display: { precondition($0 == nil) })
                precondition(token != nil)
            }
            scheduler.update(visible: Set(ids))
            let ready = await Task.detached { began.wait(timeout: .now()+10) == .success }.value
            precondition(ready)
            try await change(scheduler)
            resume.signal()
            await scheduler.waitForIdle()
            precondition(log.values == [active])
        }
        try await delayed { $0.retire() }
        try await delayed { $0.update(visible: []) }
        try await delayed { _ in try writer.select(ids[1]) }
        try writer.select(active)
        precondition(ThumbnailScheduler(source: source, book: book) == nil)
        book = try ThumbnailBook(ordinary: turns, paper: CGSize(width: 300, height: 400))
        source = NotebookRoutes.Page(book: book.id, pageID: active, session: book.session,
                                     order: ids, revision: source.revision)
        let after = try files()
        precondition(before == after)
        print("PASS retirement, empty viewport, stale selection and 100 unchanged archives")
        try await delayed { _ in
            let edit = writer.pages.replace(Data([101]), on: active)!
            let ok = try await writer.pages.persist(edit)
            precondition(ok)
        }
        precondition(ThumbnailScheduler(source: source, book: book) == nil)
        let fresh = NotebookRoutes.Page(book: book.id, pageID: active, session: book.session,
                                        order: ids, revision: source.revision + 1)
        precondition(ThumbnailScheduler(source: fresh, book: book) != nil)
        writer.renewPaperSession()
        precondition(ThumbnailScheduler(source: fresh, book: book) == nil)
        let final = try files()
        precondition(ids.indices.filter { before[$0] != final[$0] } == [98])
        print("PASS obsolete revision, retired session and only the controlled edit changed")
    }
}
