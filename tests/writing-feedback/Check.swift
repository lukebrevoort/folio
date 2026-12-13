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
        let single = WritingFeedback.WindowState(foreground: true, key: true, activeScenes: 1)
        var scene = single
        let feedback = WritingFeedback(window: { scene }, path: { path }, pulse: { ticks += 1 })
        let mount = Mount(feedback)
        let first = InkSurface(), second = InkSurface()
        mount.attach(first)
        var number = 0
        @MainActor func identity(_ attempt: String = "initial") -> [String: Any] {
            number += 1
            return ["feedbackSource": book.active!.uuidString, "feedbackSession": feedback.session, "feedbackCommand": String(number), "feedbackAttempt": attempt]
        }
        @MainActor func begin(_ op: String, _ page: UUID) -> WritingFeedback.Command? {
            let ticket = feedback.admit(op, page: page, active: book.active, mounted: true, request: identity())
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
        let untagged = feedback.admit("saveTool", page: b, active: b, mounted: true, request: [:])
        feedback.begin(untagged, in: book)
        try book.updateTool(tool("#224466", 3.35))
        feedback.committed(untagged, in: book, mounted: true)
        precondition(ticks == 0 && PenSettings(request: book.state(saving: false)["tool"])?.color == "#224466")
        let previousSession = identity()
        let oldScope = feedback.session
        mount.updateFeedback(on, session: oldScope)
        precondition(mount.confirmedFeedbackPath.allowed)
        let replaced = begin("saveTool", b)
        mount.attach(second)
        mount.detach(first)
        mount.updateFeedback(on, session: oldScope)
        precondition(!mount.confirmedFeedbackPath.allowed)
        try book.updateTool(tool("#998877", 3.35))
        feedback.committed(replaced, in: book, mounted: true)
        precondition(ticks == 0, "replaced surface pulsed")
        @MainActor func admit(_ request: [String: Any]) -> WritingFeedback.Command? {
            feedback.admit("saveTool", page: b, active: b, mounted: true, request: request)
        }
        precondition(admit(previousSession) == nil && admit([:]) == nil)
        precondition(admit(identity("retry")) == nil)
        let replay = identity()
        let once = admit(replay)
        precondition(once != nil)
        feedback.failed(once)
        precondition(admit(replay) == nil)
        for inactive in [WritingFeedback.WindowState(foreground: false, key: true, activeScenes: 1),
                         WritingFeedback.WindowState(foreground: true, key: false, activeScenes: 1),
                         WritingFeedback.WindowState(foreground: true, key: true, activeScenes: 2)] {
            let pending = begin("saveTool", b)
            precondition(pending != nil)
            let oldWidth = PenSettings(request: book.state(saving: false)["tool"])!.width
            try book.updateTool(tool("#998877", oldWidth == 6 ? 3.35 : 6))
            scene = inactive
            feedback.committed(pending, in: book, mounted: true)
            precondition(admit(identity()) == nil)
            scene = single
            feedback.committed(pending, in: book, mounted: true)
            precondition(ticks == 0)
        }
        try book.updateTool(tool("#998877", 3.35))
        print("PASS replacement, old session, missing identity, retry, replay, background, non-key and multi-scene")
        let latestColor = identity()
        let color = admit(latestColor)
        feedback.begin(color, in: book)
        precondition(admit(latestColor) == nil)
        precondition(admit(previousSession) == nil)
        var wrongSource = identity()
        wrongSource["feedbackSource"] = a.uuidString
        precondition(admit(wrongSource) == nil)
        var malformed = identity()
        malformed["feedbackCommand"] = "9007199254740992"
        precondition(admit(malformed) == nil)
        precondition(admit(replay) == nil)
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
        var delayed = replay
        delayed["feedbackSource"] = a.uuidString
        precondition(feedback.admit("saveTool", page: a, active: a, mounted: true, request: delayed) == nil)
        precondition(ticks == 2)
        feedback.visible(a)
        feedback.visible(a)
        precondition(ticks == 3)
        print("PASS stale and duplicate deliveries preserve newer toolbar and page acknowledgements")
        let away = begin("openPage", b)
        try book.select(b)
        feedback.committed(away, in: book, mounted: false)
        mount.attach(first) // replacement before old detach
        mount.detach(second)
        feedback.visible(b)
        let wrong = begin("openPage", a)
        try book.select(a)
        feedback.committed(wrong, in: book, mounted: false)
        feedback.visible(b)
        feedback.visible(a)
        let inactivePage = begin("openPage", b)
        try book.select(b)
        feedback.committed(inactivePage, in: book, mounted: false)
        scene = .init(foreground: false, key: true, activeScenes: 1)
        feedback.visible(b)
        scene = single
        feedback.visible(b)
        path = FeedbackPath()
        precondition(begin("openPage", a) == nil)
        precondition(ticks == 3)
        print("PASS page once after mount, stale mount, cancellation and unknown support silent")
    }
}
