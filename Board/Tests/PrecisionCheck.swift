import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

@main struct PrecisionCheck {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let store = try BoardStore(root: root)
        var editor = BoardEditor(document: try await store.create(title: "Construction"))
        try await exercisePalette(store)
        let a = CGPoint(x: -310, y: -180)
        let b = CGPoint(x: -212, y: -172)
        let curve = [a, CGPoint(x: -240, y: -90), b]
        for mode in [BoardPrecision.Mode.line, .adjust] {
            var input = BoardInput()
            input.choose(mode)
            input.precision.snap = true
            precondition(input.tool == .draw && input.precision.mode == mode)
            input.tool = .pan // Linked pages → Locate
            precondition(input.tool == .pan && input.precision == BoardPrecision())
            input.tool = .draw
            precondition(input.precision.preview(curve,color:.ink,scale:1,marks:[])?.points == curve)
        }
        print("PASS Locate exits Line and Adjust, clears snap, Draw resumes freehand")
        let normal = BoardPrecision()
        let free = normal.preview(curve, color: .ink, scale: 1, marks: [])
        precondition(free?.points == curve)
        try editor.applyStroke(free!)
        let baseline = editor.document
        var ruler = BoardPrecision(mode: .line)
        let ruled = ruler.preview(curve, color: .teal, scale: 1, marks: baseline.marks)!
        precondition(ruled.points == [a, b])
        ruler.snap = true
        let line = ruler.preview(curve, color: .teal, scale: 1, marks: baseline.marks)!
        precondition(line.points[0] == a && line.points[1].y == a.y)
        precondition(ruler.preview([a, a], color: .ink, scale: 1, marks: []) == nil)
        precondition(editor.document == baseline)  // abandon preview
        try editor.applyStroke(line)
        let before = editor.document
        let adjust = BoardPrecision(mode: .adjust, snap: true)
        precondition(adjust.preview(curve, color: .ink, scale: 1, marks: baseline.marks) == nil)
        precondition(adjust.preview([a, a], color: .ink, scale: 1, marks: before.marks) == nil)
        let change = adjust.preview(
            [line.points[1], CGPoint(x: a.x + 2, y: a.y + 120)], color: .ink, scale: 1, marks: before.marks)!
        precondition(change.id == line.id && change.color == line.color && change.points[0] == a)
        precondition(abs(change.points[1].x - a.x) < 1e-8)
        precondition(editor.document == before)
        try editor.applyStroke(change)
        let after = editor.document
        precondition(after.marks == [free!, change])
        editor.undo()
        precondition(editor.document == before)
        editor.redo()
        precondition(editor.document == after)
        let saved = try await store.save(after, camera: BoardCamera())
        let cold = try await BoardStore(root: root).load(saved.id)
        precondition(saved == cold && cold.marks == [free!, change])
        let editStart = adjust.preview(
            [a, CGPoint(x: -410, y: -170)], color: .oxide, scale: 2, marks: cold.marks)!
        precondition(editStart.id == line.id && editStart.points[1] == change.points[1])
        ruler.disable()
        precondition(
            ruler == normal && ruler.preview(curve, color: .ink, scale: 1, marks: [])!.points == curve)
        print(
            "PASS freehand, opt-in, disabled, cancellation, both endpoints, UUID, color, Undo/Redo and cold geometry"
        )
        let snap = BoardPrecision(mode: .line, snap: true)
        for scale: CGFloat in [1.0 / 1024, 0.25, 1, 2.5, 16] {
            var camera = BoardCamera()
            let size = CGSize(width: 768, height: 600)
            camera.zoom(by: scale, at: CGPoint(x: 384, y: 300), size: size)
            camera.jump(a)
            for i in 0..<24 {
                let theta = CGFloat(i) * CGFloat.pi / 12 + 0.04
                let length = max(200, 10 / scale)
                let p = CGPoint(x: a.x + length * cos(theta), y: a.y + length * sin(theta))
                let result = snap.preview(
                    [a, p].map { camera.world(camera.screen($0, size), size) }, color: .ink, scale: scale,
                    marks: [])!
                let endpoint = result.points[1]
                let angle = CGFloat(i) * CGFloat.pi / 12
                precondition(
                    hypot(endpoint.x - a.x - length * cos(angle), endpoint.y - a.y - length * sin(angle))
                        < 1e-6)
            }
        }
        let extent = CGSize(width: 320, height: 520)
        var view = BoardCamera()
        let gesture = BoardPrecision.Contact(camera: view, size: extent, tool: snap)
        precondition(gesture.admits(snap, view, extent))
        precondition(!gesture.admits(normal, view, extent))
        precondition(!gesture.admits(snap, view, CGSize(width: 520, height: 320)))
        view.pan(CGPoint(x: 10, y: 0))
        precondition(!gesture.admits(snap, view, extent))
        let tie = BoardMark(points: line.points, color: .oxide)
        let chosen = adjust.preview(
            [a, CGPoint(x: -280, y: -130)], color: .ink, scale: 2, marks: [line, tie])
        precondition(chosen?.id == tie.id)
        let outside = CGPoint(x: a.x, y: a.y + 9)
        precondition(adjust.preview([outside, b], color: .ink, scale: 2, marks: [line]) == nil)
        let edge = snap.preview(
            [CGPoint(x: 32700, y: -300), CGPoint(x: 36000, y: -210)], color: .ink, scale: 1, marks: [])!
        precondition(edge.points.last == CGPoint(x: 32768, y: -300))
        precondition(snap.preview([CGPoint(x: 40000, y: 0), a], color: .ink, scale: 1, marks: []) == nil)
        print("PASS 120 world-space snap cases, negative coordinates, both zoom limits and edge clamp")
    }

    static func exercisePalette(_ store: BoardStore) async throws {
        var editor = BoardEditor(document: try await store.create(title: "Mixed ink"))
        let link = BoardLink(book: UUID(), page: UUID(), region: CGRect(x: 1, y: 1, width: 4, height: 4))
        try editor.attach(link)
        let points = [CGPoint(x: 0, y: 0), CGPoint(x: 30, y: 0)]
        for (index, nib) in BoardMark.Nib.allCases.enumerated() {
            var line = BoardMark(points: points, color: .ink, style: .init(nib: nib, size: 2.1, rgb: 0x1e52ad))
            line = line.translated(by: CGPoint(x: 0, y: index * 20))
            precondition(line.width == [2.1, 4.1, 9.1][index])
            try editor.applyStroke(line)
        }
        let snapshot = editor.document
        let thin = snapshot.marks[0]
        let corner = CGPoint(x: thin.bounds.maxX, y: thin.bounds.maxY)
        let enlarged = snapshot.transformed([thin.id], from: corner,
            to: CGPoint(x: corner.x + thin.bounds.width, y: corner.y + thin.bounds.height),
            anchor: thin.bounds.origin)
        precondition(enlarged[0].bounds.origin == thin.bounds.origin)
        precondition(abs(enlarged[0].points.last!.x - enlarged[0].points.first!.x - 60) < 1e-9)
        precondition(enlarged[1] == snapshot.marks[1])
        let saved = try await store.save(snapshot, camera: BoardCamera())
        let loaded = try await store.load(saved.id)
        precondition(loaded == saved && loaded.format == 4 && loaded.cards == [link])
        let path = [CGPoint(x: -2, y: -5), CGPoint(x: 40, y: -4), CGPoint(x: 32, y: 23),
                    CGPoint(x: 15, y: 24), CGPoint(x: -3, y: 26)]
        let ids = snapshot.enclosed(by: path)
        precondition(ids == Set(snapshot.marks.prefix(2).map(\.id)))
        let a = CGPoint(x: 30, y: 20), b = CGPoint(x: 60, y: 40)
        let preview = snapshot.transformed(ids, from: a, to: b, anchor: .zero)
        precondition(editor.document == snapshot && preview[2] == snapshot.marks[2])
        precondition(preview[0].points[0] == .zero && preview[1].points[1] == b)
        try editor.editSelection(ids, from: a, to: b, anchor: .zero)
        precondition(editor.document.marks == preview)
        editor.undo()
        precondition(editor.document == snapshot)
        editor.redo()
        precondition(editor.document.marks == preview)
        editor.undo()
        let swept = snapshot.erased(from: CGPoint(x: 15, y: -8), to: CGPoint(x: 15, y: 29), radius: 1)
        precondition(swept == ids)
        try editor.editSelection(swept, from: a, to: b, erase: true)
        precondition(editor.document.marks == [snapshot.marks[2]])
        editor.undo()
        precondition(editor.document == snapshot)
        let frame = CGRect(x: -10, y: -10, width: 50, height: 60)
        let object = try BoardObject(capturing: snapshot, in: frame, title: "Styled")
        try await store.saveObject(object)
        let items = try await store.objects()
        precondition(items.items == [object])
        try editor.place(object, at: CGPoint(x: 500, y: 500))
        let group = editor.document.marks.suffix(3)
        precondition(group.map(\.style) == snapshot.marks.map(\.style))
        precondition(editor.document.expanded([group.last!.id]) == Set(group.map(\.id)))
        let before = editor.document
        do {
            try editor.editSelection(ids, from: .zero, to: CGPoint(x: 40000, y: 0))
            fatalError("unbounded move")
        } catch BoardFault.limit {}
        do {
            try editor.append(BoardMark(points: points, color: .ink, style: .init(size: 0)))
            fatalError("invalid style")
        } catch BoardFault.invalid {}
        precondition(editor.document == before)
        print("PASS mixed styles, cold save, lasso resize, swept erase, grouped object, invalid edit rejection")
    }
}
