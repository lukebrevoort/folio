
// Compiled only in this Linux fixture, at the end of a temporary copy of
// InkEditor.swift. Expose its real history availability without a second stack.
private extension InkEditor {
    var availability: (undo: Bool, redo: Bool) {
        guard let handle = active, let stack = history[handle.page],
              stack.revision == handle.revision else { return (false, false) }
        return (!stack.undo.isEmpty, !stack.redo.isEmpty)
    }
}

private struct Line: Codable {
    let color: String
    let width: Double
    let points: [CGPoint]
}

private enum Sketch: StrokeArchive {
    static func read(_ bytes: Data) throws -> [Line] {
        try JSONDecoder().decode([Line].self, from: bytes)
    }
    static func write(_ strokes: [Line]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(strokes)
    }
    static func bounds(_ line: Line) -> CGRect {
        let box = line.points.reduce(CGRect.null) { $0.union(CGRect(origin: $1, size: .zero)) }
        return box.insetBy(dx: -line.width / 2, dy: -line.width / 2)
    }
    static func translate(_ line: Line, by delta: CGSize) -> Line {
        Line(color: line.color, width: line.width, points: line.points.map {
            CGPoint(x: $0.x + delta.width, y: $0.y + delta.height)
        })
    }
    static let seed = makeSeed()
    private static func makeSeed() -> [Line] {
        var lines: [Line] = []
        func add(_ color: String, _ width: Double, _ xy: [(Int, Int)]) {
            lines.append(Line(color: color, width: width, points: xy.map { CGPoint(x: $0.0, y: $0.1) }))
        }
        let navy = "#214e85", pine = "#2d7667", amber = "#cc602f"
        add(navy, 5, [(75,287),(111,245),(136,223),(174,168),(193,142),(202,139),(223,174),(267,233),(303,272),(320,289)])
        add(navy, 4, [(153,199),(174,195),(185,211),(204,184),(220,202),(235,191)])
        add(navy, 5, [(256,217),(287,173),(296,168),(341,237),(382,287)])
        add(navy, 4, [(273,195),(291,201),(300,192),(320,207)])
        add(navy, 4, [(76,290),(155,288),(228,291),(312,288),(382,290)])
        add(amber, 5, [(603,103),(588,106),(576,116),(571,128),(572,145),(580,158),(594,166),(610,165),(623,158),(632,145),(633,129),(625,114),(613,105),(602,103)])
        for i in 0..<10 {
            let a = Double(i) * .pi / 5
            let x = cos(a), y = sin(a)
            let inner = (Int(602 + x * 45), Int(134 + y * 45))
            let outer = (Int(602 + x * 58), Int(134 + y * 58))
            add(amber, 4, [inner, outer])
        }
        add(pine, 5, [(453,294),(497,269),(517,262),(533,260),(578,272),(611,285),(657,276),(695,281),(730,299)])
        add(pine, 4, [(633,275),(630,213),(632,202),(643,224),(635,222),(653,246),(639,241),(660,266),(634,260),(609,267),(624,243),(613,249),(626,223),(620,228),(631,201)])
        add(navy, 4, [(174,349),(230,347),(328,350),(397,348),(436,349)])
        add(navy, 4, [(488,349),(540,347),(616,350)])
        add(navy, 4, [(311,382),(342,381),(409,383),(479,380)])
        return lines
    }
}

private struct Request: Decodable {
    let op: String
    let scope: String?
    let points: [CGPoint]?
    let dx, dy: Double?
}

private struct Path: Encodable {
    let id: Int
    let d, color: String
    let width: Double
    let selected: Bool
}

private struct Snapshot: Encodable {
    let scope: String
    let revision: UInt64
    let paths: [Path]
    let count: Int
    let left, top, right, bottom: Double
    let canUndo, canRedo: Bool
}

private typealias Editor = InkEditor<Sketch>

private final class Preview {
    private let editor: Editor
    private let page: UUID
    private var scope = UUID().uuidString
    private let paper = CGRect(x: 0, y: 0, width: 800, height: 480)

    init(_ store: isolated PageStore) throws {
        page = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
        let other = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
        _ = try store.createIfMissing(id: page, ink: Sketch.write(Sketch.seed))
        _ = try store.createIfMissing(id: other, ink: Sketch.write([Sketch.seed[5]]))
        editor = Editor(store: store)
        _ = try editor.open(page, store: store)
    }

    func read(_ store: isolated PageStore) throws -> Snapshot {
        let saved = try store.load(page)
        let lines = try Sketch.read(saved.ink)
        let selected = Set(editor.selected)
        let group = selected.reduce(CGRect.null) { $0.union(Sketch.bounds(lines[$1])) }
        let rect = selected.isEmpty ? .zero : group.insetBy(dx: -10, dy: -10)
        let paths = lines.enumerated().map { i, line in
            Path(id: i, d: "M" + line.points.map { "\($0.x) \($0.y)" }.joined(separator: " L"),
                 color: line.color, width: line.width, selected: selected.contains(i))
        }
        let availability = editor.availability
        return Snapshot(scope: scope, revision: saved.revision, paths: paths, count: selected.count,
                        left: rect.minX, top: rect.minY, right: rect.maxX, bottom: rect.maxY,
                        canUndo: availability.undo, canRedo: availability.redo)
    }

    func edit(_ request: Request, _ store: isolated PageStore) throws {
        guard request.scope == scope, let handle = editor.active else { throw InkEditError.stale }
        // Only the current request can spend this handle. Rotate even on refusal.
        scope = UUID().uuidString
        let action: Editor.Action
        switch request.op {
        case "select":
            guard let points = request.points, (3...1024).contains(points.count),
                  points.allSatisfy({ paper.contains($0) }) else { throw InkEditError.invalidGeometry }
            action = .select(points)
        case "move":
            guard let dx = request.dx, let dy = request.dy, !editor.selected.isEmpty else {
                throw InkEditError.refused
            }
            let lines = try Sketch.read(store.load(page).ink)
            for index in editor.selected {
                let moved = Sketch.bounds(lines[index]).offsetBy(dx: dx, dy: dy)
                guard paper.contains(moved) else { throw InkEditError.invalidGeometry }
            }
            action = .move(CGSize(width: dx, height: dy))
        case "cancel": action = .cancel
        case "undo": action = .undo
        case "redo": action = .redo
        default: throw InkEditError.refused
        }
        try editor.apply(action, using: handle, store: store)
    }
}

@main
private enum Run {
    static func main() async throws {
        let store = try PageStore(directory: URL(fileURLWithPath: CommandLine.arguments[1]))
        let preview = try await Preview(store)
        while let line = readLine() {
            let answer: Data
            do {
                let request = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
                if request.op == "state" {
                    answer = try JSONEncoder().encode(await preview.read(store))
                } else {
                    try await preview.edit(request, store)
                    answer = Data(#"{"error":""}"#.utf8)
                }
            } catch InkEditError.stale {
                answer = Data(#"{"error":"The page changed. Try again."}"#.utf8)
            } catch InkEditError.invalidGeometry {
                answer = Data(#"{"error":"Use a complete loop or move the whole selection on the page."}"#.utf8)
            } catch {
                answer = Data(#"{"error":"Could not apply this edit. Check the saved page."}"#.utf8)
            }
            FileHandle.standardOutput.write(answer + Data([10]))
        }
    }
}
