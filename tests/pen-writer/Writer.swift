import Foundation

#if os(Linux) && compiler(<6.2)
extension CGPoint: @retroactive Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(x)
        hasher.combine(y)
    }
}
#endif

// Browser samples only. All history, admission and persistence belong to EditingSession.
private enum Paper: StrokeArchive {
    struct Stroke: Codable {
        let color: String
        let penWidth: Double
        let points: [CGPoint]
    }
    static func read(_ bytes: Data) throws -> [Stroke] {
        try JSONDecoder().decode([Stroke].self, from: bytes)
    }
    static func write(_ strokes: [Stroke]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(strokes)
    }
    static func bounds(_ stroke: Stroke) -> CGRect {
        stroke.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
            .insetBy(dx: -stroke.penWidth / 2, dy: -stroke.penWidth / 2)
    }
    static func translate(_ stroke: Stroke, by delta: CGSize) -> Stroke {
        Stroke(color: stroke.color, penWidth: stroke.penWidth, points: stroke.points.map {
            CGPoint(x: $0.x + delta.width, y: $0.y + delta.height)
        })
    }
}

private struct Request: Decodable, Equatable {
    var op: String
    let scope, color: String?
    let penWidth: Double?
    let width, height: Int?
    let points: [CGPoint]?
}

private struct Snapshot: Encodable {
    struct Path: Encodable {
        let id: Int
        let penWidth: Double
        let color, points: String
    }
    let scope, revision, error: String
    let width, height: Int
    let defaultPenWidth: Double
    let paths: [Path]
    let pending, canUndo, canRedo, faultArmed, accepted: Bool
}

@MainActor private final class Writer {
    typealias Owner = EditingSession<Paper>
    private let owner: Owner
    private var frame: Owner.Frame
    private let directory: URL
    private var width = 0, height = 0
    private var untilFailure: Int?
    // One opaque browser generation per attempt. Never decode a Swift ticket from the wire.
    private var scope = UUID().uuidString
    private var receipt: (request: Request, adopted: Bool)?

    init(root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        directory = root.appendingPathComponent("folio-pages")
        (owner, frame) = try await Owner.resume(directory: root, blank: Paper.write([]))
        if ProcessInfo.processInfo.environment["FOLIO_REFUSE_SECOND"] == "1" { untilFailure = 2 }
    }

    private func snapshot(error: String = "", accepted: Bool = false) throws -> Snapshot {
        let page = frame.page
        // Match Exact's coordinate strings so an acknowledgement leaves the SVG intact.
        func unit(_ x: CGFloat) -> String { x.rounded() == x ? String(Int(x)) : String(Double(x)) }
        let paths = try Paper.read(page.archive).enumerated().map { index, line in
            Snapshot.Path(id: index, penWidth: line.penWidth, color: line.color,
                          points: line.points.map { "\(unit($0.x)),\(unit($0.y))" }.joined(separator: " "))
        }
        return Snapshot(scope: scope, revision: String(page.revision), error: error,
                        width: width, height: height, defaultPenWidth: PenSettings.initial.width, paths: paths,
                        pending: page.pending, canUndo: page.canUndo, canRedo: page.canRedo,
                        faultArmed: untilFailure != nil, accepted: accepted)
    }

    private func submit(_ command: Owner.Command) async throws {
        switch await owner.send(command, using: frame.ticket) {
        case .accepted(let next): frame = next
        case .refused(let next):
            frame = next
            throw InkEditError.refused
        case .dropped: throw InkEditError.stale
        }
    }

    private func draw(_ request: Request) async throws {
        guard let w = request.width, let h = request.height,
              (1...4096).contains(w), (1...4096).contains(h),
              width == 0 || (w == width && h == height),
              let color = request.color, ["#23272c", "#1e52ad", "#ad3946"].contains(color),
              let penWidth = request.penWidth, [2.1, PenSettings.initial.width, 6.2].contains(penWidth),
              let points = request.points, (2...1024).contains(points.count),
              points.allSatisfy({ (0...CGFloat(w)).contains($0.x) && (0...CGFloat(h)).contains($0.y) })
        else { throw InkEditError.invalidGeometry }
        var strokes = try Paper.read(frame.page.archive)
        strokes.append(Paper.Stroke(color: color, penWidth: penWidth, points: points))
        let bytes = try Paper.write(strokes)
        _ = try InkEditor<Paper>.validated(bytes)

        // The opt-in fault makes only this new disposable directory read-only.
        // The regular PageStore commit must actually fail. Retry gets the original pending edit.
        let denyWrite = untilFailure == 1
        if denyWrite { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path) }
        func restore() throws {
            if denyWrite {
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            }
        }
        do {
            try await submit(.beginStroke)
            width = w
            height = h
            if let n = untilFailure { untilFailure = n == 1 ? nil : n - 1 }
            try await submit(.finishStroke(bytes))
        } catch {
            try restore()
            throw error
        }
        try restore()
    }

    func answer(_ line: String) async throws -> Snapshot {
        guard var request = try? JSONDecoder().decode(Request.self, from: Data(line.utf8))
        else { return try snapshot(error: "Invalid request") }
        if request.op == "state" { return try snapshot() }
        if request.op == "check" {
            // A reply can be lost with more ink waiting. Check the entire original
            // command, including its generation. Never append on a check.
            request.op = request.points == nil ? "retry" : "pen"
            if request.scope == scope {
                // Retire a request which never arrived, including any late copy.
                scope = UUID().uuidString
                receipt = (request, false)
            }
            guard let receipt, receipt.request == request else { return try snapshot(error: "Page changed") }
            return try snapshot(accepted: receipt.adopted)
        }
        guard request.scope == scope else { return try snapshot(error: "Page changed") }
        scope = UUID().uuidString
        receipt = nil
        let page = frame.page
        do {
            switch request.op {
            case "pen" where !page.pending: try await draw(request)
            case "retry" where page.pending: try await submit(.retry)
            case "undo" where !page.pending && page.canUndo: try await submit(.tool(.undo))
            case "redo" where !page.pending && page.canRedo: try await submit(.tool(.redo))
            default: throw InkEditError.refused
            }
            receipt = (request, true)
            return try snapshot(accepted: true)
        } catch {
            // Only an adopted stroke may leave the browser's unsent list on a failed save.
            let retained = request.op == "pen" && !page.pending && frame.page.pending
            if retained || (request.op == "retry" && frame.page.pending) { receipt = (request, retained) }
            return try snapshot(error: frame.page.pending ? "Unsaved ink" : "Edit refused", accepted: retained)
        }
    }
}

@main private enum Run {
    @MainActor static func main() async throws {
        let writer = try await Writer(root: URL(fileURLWithPath: CommandLine.arguments[1]))
        while let line = readLine() {
            let reply = try await writer.answer(line)
            FileHandle.standardOutput.write(try JSONEncoder().encode(reply) + Data([10]))
        }
    }
}
