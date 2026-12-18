#if os(Linux) && compiler(<6.2)
// Foundation 6.1 has CGPoint equality but no Hashable conformance.
extension CGPoint: @retroactive Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(x)
        hasher.combine(y)
    }
}
#endif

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
    let phase: String
    let pageID: UUID
}

private typealias Editor = InkEditor<Sketch>

private final class Preview {
    private let editor: Editor
    private(set) var page: UUID
    private(set) var ids: [UUID]
    private(set) var draft: Draft?
    struct Draft: PageSwipeEdit {
        let pageID, session: UUID
        let handle: Editor.Handle
        let delta: CGSize
        let bytes: Data
    }
    let session = UUID()
    private(set) var scope = UUID().uuidString
    private let paper = CGRect(x: 0, y: 0, width: 800, height: 480)

    init(_ store: isolated PageStore) throws {
        page = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
        let other = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
        ids = [other, page]
        _ = try store.createIfMissing(id: page, ink: Sketch.write(Sketch.seed))
        _ = try store.createIfMissing(id: other, ink: Sketch.write([Sketch.seed[5]]))
        editor = Editor(store: store)
        _ = try editor.open(page, store: store)
    }

    func read(_ store: isolated PageStore, phase: String) throws -> Snapshot {
        let saved = try store.load(page)
        let lines = try Sketch.read(draft?.bytes ?? saved.ink)
        let selected = Set(draft == nil ? editor.selected : [])
        let group = selected.reduce(CGRect.null) { $0.union(Sketch.bounds(lines[$1])) }
        let rect = selected.isEmpty ? .zero : group.insetBy(dx: -10, dy: -10)
        let paths = lines.enumerated().map { i, line in
            Path(id: i, d: "M" + line.points.map { "\($0.x) \($0.y)" }.joined(separator: " L"),
                 color: line.color, width: line.width, selected: selected.contains(i))
        }

        return Snapshot(scope: scope, revision: saved.revision, paths: paths, count: selected.count,
                        left: rect.minX, top: rect.minY, right: rect.maxX, bottom: rect.maxY,
                        phase: phase, pageID: page)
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
            let delta = CGSize(width: dx, height: dy)
            var selection = editor.selected
            var clipboard: [Line] = []
            let base = try store.load(page)
            guard base.revision == handle.revision, handle.page == page,
                  let bytes = try Editor.plan(.move(delta), original: base.ink,
                    indices: editor.selected, selected: &selection, clipboard: &clipboard)
            else { throw InkEditError.refused }
            draft = Draft(pageID: page, session: session, handle: handle, delta: delta, bytes: bytes)
            return
        case "cancel": action = .cancel
        default: throw InkEditError.refused
        }
        try editor.apply(action, using: handle, store: store)
    }

    func rotate() { scope = UUID().uuidString }

    func commit(_ target: Draft, _ store: isolated PageStore) throws {
        guard draft == target, target.handle == editor.active else { throw InkEditError.stale }
        let updated = try editor.apply(.move(target.delta), using: target.handle, store: store)
        let saved = try store.load(page)
        guard saved.ink == target.bytes, saved.revision == updated.revision,
              updated.revision > target.handle.revision else { throw InkEditError.refused }
        draft = nil
    }

    func append(_ target: Draft, _ store: isolated PageStore) throws {
        let saved = try store.load(page)
        guard ids.count == 2, ids.last == page, target.pageID == page,
              saved.revision == editor.active?.revision, saved.ink == target.bytes,
              draft == nil else { throw InkEditError.stale }
        let blank = try store.create(ink: Sketch.write([]))
        _ = try editor.open(blank.id, store: store)
        page = blank.id
        ids.append(page)
    }
}

@MainActor private final class Gate {
    typealias Swipe = PageSwipe<Preview.Draft>
    let policy = Swipe(allowCreation: true)
    enum Phase: String { case lasso, draft, refused, saved, blank, stopped }
    var phase = Phase.lasso
    var acknowledged: Preview.Draft?

    func perform(_ r: Request, _ preview: Preview, _ store: PageStore) async throws {
        guard r.scope == preview.scope else { throw InkEditError.stale }
        if phase == .lasso {
            try await preview.edit(r, store)
            if preview.draft != nil { phase = .draft }
            return
        }
        preview.rotate()
        if r.op == "retry", phase == .refused, let draft = preview.draft {
            phase = .stopped
            try await preview.commit(draft, store)
            acknowledged = draft
            phase = .saved
            return
        }
        guard r.op == "swipe", let points = r.points, points.count == 2,
              phase != .blank, phase != .stopped else { throw InkEditError.refused }
        let size = CGSize(width: 800, height: 480)
        let view = PaperViewport(pageID: preview.page, paper: size, size: size)!
        let ink: Swipe.Ink
        if phase == .draft, let draft = preview.draft { ink = .needsCommit(draft) }
        else if phase == .saved, let edit = acknowledged { ink = .saved(edit) }
        else { ink = .blocked }
        let context = Swipe.Context(session: preview.session, pages: preview.ids, viewport: view,
                                    ink: ink, pencilIdle: true, navigationIdle: true, horizontalPanRoom: 0)
        guard let token = policy.begin(at: points[0], singleDirectFinger: true, in: context) else { return }
        switch policy.release(token, at: points[1], singleDirectFinger: true, in: context) {
        case .requestCommit(let edit) where edit == preview.draft:
            // Deliberate fixture refusal before touching the store. Retire this swipe.
            guard policy.complete(token, committed: nil, in: context) == .refuse else { throw InkEditError.refused }
            phase = .refused
        case .requestCreation(let source, let ticket) where source == preview.page && token == ticket:
            guard let edit = acknowledged, phase == .saved else { throw InkEditError.stale }
            phase = .stopped
            try await preview.append(edit, store)
            policy.finishCreation(ticket, published: true)
            phase = .blank
        default: break
        }
    }
}

@main
private enum Run {
    static func main() async throws {
        let store = try PageStore(directory: URL(fileURLWithPath: CommandLine.arguments[1]))
        let preview = try await Preview(store)
        let gate = Gate()
        while let line = readLine() {
            let answer: Data
            do {
                let request = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
                if request.op == "state" {
                    answer = try JSONEncoder().encode(await preview.read(store, phase: gate.phase.rawValue))
                } else {
                    try await gate.perform(request, preview, store)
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
