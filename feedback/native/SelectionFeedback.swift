// Optional host adapter. No generator is installed by this file.
struct FeedbackPath {
    var supported = false
    var systemSilent = false
    var enabled = false
    var muted = true

    var allowed: Bool { supported && systemSilent && enabled && !muted }
}

struct CommittedPen {
    let rgb: UInt32
    let width: Double
}

// Mirrors SelectionReceipt in selection.contract. Exact owns toolbar deduplication
// and playback. A missing committed value means no successful persistence.
struct PenFeedbackReceipt: Encodable {
    let session: String
    let command: Int
    let page: String
    let ok: Bool
    let outcome: String
    let changedField: String
    let supported: Bool
    let systemSilent: Bool

    init(session: String, command: Int, page: String, previous: CommittedPen,
         committed: CommittedPen?, retry: Bool, path: FeedbackPath) {
        self.session = session
        self.command = command
        self.page = page
        ok = committed != nil
        supported = path.supported
        systemSilent = path.systemSilent
        outcome = committed == nil ? "failed" : (retry ? "retry" : "applied")
        guard let pen = committed, path.allowed, !retry,
              previous.width.isFinite, pen.width.isFinite else {
            changedField = ""
            return
        }
        switch (previous.rgb != pen.rgb, previous.width != pen.width) {
        case (true, false): changedField = "color"
        case (false, true): changedField = "width"
        default: changedField = ""
        }
    }
}

// Separate from pen commands. Keep one instance per mount. The injected sink
// is the only page feedback route and must be silent by default.
@MainActor
final class PageSelectionFeedback {
    private let session: String
    private let pulse: () -> Void
    private var latest = 0
    private var pending: (source: String, target: String)?

    init(session: String, pulse: @escaping () -> Void = {}) {
        self.session = session
        self.pulse = pulse
    }

    func cancel() { pending = nil }

    func begin(command: Int, from: String, to: String, path: FeedbackPath) {
        guard command > latest else { return }
        latest = command
        pending = nil
        guard path.allowed, !session.isEmpty, !from.isEmpty, !to.isEmpty, from != to else { return }
        pending = (from, to)
    }

    // Supply the actual previous and selected pages from the committed transaction.
    func finish(session: String, command: Int, previous: String, committed: String?,
                active: String, path: FeedbackPath) {
        guard session == self.session, command == latest, let pending else { return }
        cancel()
        guard path.allowed, previous == pending.source,
              committed == pending.target, active == pending.target else { return }
        pulse()
    }
}
