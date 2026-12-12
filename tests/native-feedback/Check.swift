import Foundation

@main
struct Check {
    @MainActor static func main() throws {
        let on = FeedbackPath(supported: true, systemSilent: true, enabled: true, muted: false)
        var unsupported = on, disabled = on, muted = on, handled = on
        unsupported.supported = false
        disabled.enabled = false
        muted.muted = true
        handled.systemSilent = false
        let off = [unsupported, disabled, muted, handled, FeedbackPath()]

        var pulses = 0
        let mock = PageSelectionFeedback(session: "mount") { pulses += 1 }
        @MainActor func send(_ n: Int, _ path: FeedbackPath = on, to: String = "B") {
            mock.begin(command: n, from: "A", to: to, path: path)
        }
        @MainActor func ack(_ n: Int, _ path: FeedbackPath = on, session: String = "mount",
                            previous: String = "A", committed: String? = "B", active: String = "B") {
            mock.finish(session: session, command: n, previous: previous, committed: committed,
                        active: active, path: path)
        }
        send(1)
        precondition(pulses == 0)
        ack(1)
        precondition(pulses == 1)
        ack(1)
        send(1)
        ack(1)
        send(2, to: "A")
        ack(2, committed: "A", active: "A")
        send(3)
        ack(3, committed: nil)
        ack(3)
        send(4)
        mock.cancel()
        ack(4)
        send(5)
        ack(5, active: "C")
        send(6)
        ack(6, previous: "C")
        send(7)
        ack(7, committed: "C")
        for (i, path) in off.enumerated() {
            let n = 8 + 2 * i
            send(n, path)
            ack(n)
            send(n + 1)
            ack(n + 1, path)
            ack(n + 1)
        }
        send(18)
        send(19)
        ack(18)
        ack(19, session: "old")
        precondition(pulses == 1)
        ack(19)
        precondition(pulses == 2)
        print("PASS page mock received two requests for two eligible changes")

        let old = CommittedPen(rgb: 0x112233, width: 3)
        let color = CommittedPen(rgb: 0xAABBCC, width: 3)
        let width = CommittedPen(rgb: old.rgb, width: 5)
        let both = CommittedPen(rgb: color.rgb, width: width.width)
        var rows: [String] = []
        func record(_ field: String, _ committed: CommittedPen?, expected: Bool = false,
                    retry: Bool = false, path: FeedbackPath = on) throws {
            let receipt = PenFeedbackReceipt(session: "session", command: rows.count + 1, page: "A",
                                             previous: old, committed: committed, retry: retry, path: path)
            let json = try JSONEncoder().encode(receipt)
            let object = try JSONSerialization.jsonObject(with: json) as! [String: Any]
            let keys = ["session", "command", "page", "ok", "outcome", "changedField", "supported", "systemSilent"]
            precondition(Set(object.keys) == Set(keys))
            let cells = keys.map { object[$0] as? String ?? String(describing: object[$0]!) }
            rows.append(([field, expected ? "1" : "0"] + cells).joined(separator: "\t"))
        }
        try record("color", color, expected: true)
        try record("width", width, expected: true)
        try record("color", old)
        try record("width", old)
        try record("color", both)
        try record("color", width)
        try record("color", nil)
        try record("width", width, retry: true)
        for path in off { try record("color", color, path: path) }
        try rows.joined(separator: "\n").write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
        print("Generated \(rows.count) Swift receipts for the Exact runner")
    }
}
