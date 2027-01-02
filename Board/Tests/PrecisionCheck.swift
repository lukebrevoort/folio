import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif

@main struct PrecisionCheck {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let store = try BoardStore(root: root)
        var editor = BoardEditor(document: try await store.create(title: "Construction"))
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
}
