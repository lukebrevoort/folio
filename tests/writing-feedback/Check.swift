import Foundation

@main
struct Check {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var deny = false
        let book = try InkNotebook(directory: root) { bytes, url in
            if deny { throw CocoaError(.fileWriteNoPermission) }
            try bytes.write(to: url, options: .atomic)
        }
        try await book.resume(blank: Data())
        let a = book.active!
        try await book.create(blank: Data())
        let b = book.active!
        let on = FeedbackPath(supported: true, systemSilent: true, enabled: true, muted: false)
        var path = on
        var ticks = 0
        let feedback = WritingFeedback(path: { path }, pulse: { ticks += 1 })
        @MainActor func begin(_ op: String, _ page: UUID) -> WritingFeedback.Command? {
            let ticket = feedback.admit(op, page: page, active: book.active, mounted: true)
            feedback.begin(ticket, in: book)
            return ticket
        }
        @MainActor func tool(_ color: String, _ width: Double) -> PenSettings {
            PenSettings(request: ["color": color, "width": width, "custom": [], "recents": [color]])!
        }
        for op in ["preview", "retry", "undo", "state", "newPage"] {
            precondition(begin(op, b) == nil)
        }
        precondition(begin("openPage", b) == nil && begin("saveTool", a) == nil)
        let color = begin("saveTool", b)
        precondition(ticks == 0)
        try book.updateTool(tool("#1122AA", 3.35))
        feedback.committed(color, in: book, mounted: true)
        precondition(ticks == 1)
        feedback.committed(color, in: book, mounted: true)
        let same = begin("saveTool", b)
        try book.updateTool(tool("#1122aa", 3.35))
        feedback.committed(same, in: book, mounted: true)
        precondition(ticks == 1)
        let width = begin("saveTool", b)
        try book.updateTool(tool("#1122aa", 6))
        feedback.committed(width, in: book, mounted: true)
        precondition(ticks == 2)
        print("PASS committed color and width once each, no preview, repeat or equivalent RGB")
        deny = true
        let failed = begin("saveTool", b)
        do {
            try book.updateTool(tool("#FFFFFF", 6))
            fatalError("expected rejected index write")
        } catch let error as CocoaError where error.code == .fileWriteNoPermission {
            feedback.failed(failed)
        }
        deny = false
        let stale = begin("saveTool", b)
        let latest = begin("saveTool", b)
        try book.updateTool(tool("#FFFFFF", 6))
        feedback.committed(failed, in: book, mounted: true)
        feedback.committed(stale, in: book, mounted: true)
        path.muted = true
        feedback.committed(latest, in: book, mounted: true)
        path = on
        feedback.committed(latest, in: book, mounted: true)
        precondition(ticks == 2)
        print("PASS rejected, superseded, muted and replayed writes silent")
        let page = begin("openPage", a)
        try book.select(a)
        feedback.committed(page, in: book, mounted: false)
        precondition(ticks == 2)
        feedback.visible(a)
        feedback.visible(a)
        precondition(ticks == 3)
        let away = begin("openPage", b)
        try book.select(b)
        feedback.committed(away, in: book, mounted: false)
        feedback.cancel() // deactivation before mount
        feedback.visible(b)
        let wrong = begin("openPage", a)
        try book.select(a)
        feedback.committed(wrong, in: book, mounted: false)
        feedback.visible(b)
        feedback.visible(a)
        path = FeedbackPath()
        precondition(begin("openPage", b) == nil)
        precondition(ticks == 3)
        print("PASS page once after mount, stale mount, cancellation and unknown support silent")
    }
}
