import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@main struct BoardChecks {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let sentinel = root.appendingPathComponent("legacy.folio-page")
        try Data([0,1,2]).write(to: sentinel)
        let store = try BoardStore(root: root)
        let initial = try await store.create(title: "Study")
        let other = try await store.create(title: "Study")
        precondition(other.id != initial.id)
        var editor = BoardEditor(document: initial)
        let size = CGSize(width: 768, height: 640)
        let a = BoardMark(points: [CGPoint(x: -75, y: -50), CGPoint(x: 0, y: 0)], color: .oxide)
        let b = BoardMark(points: [CGPoint(x: 45, y: 24)], color: .ink)
        try editor.append(a)
        try editor.append(b)
        let source = editor.document.marks
        precondition(a.bounds.minX < -75 && a.bounds.maxX > 0)
        precondition(editor.document.hit(CGPoint(x: -36,y: -24), tolerance: 2) == a.id)
        precondition(editor.document.hit(CGPoint(x: -75,y: 0), tolerance: 2) == nil)
        var view = BoardCamera()
        for i in 0..<40 {
            let anchor = CGPoint(x: 75+i, y: 220-i)
            let world = view.world(anchor, size)
            view.zoom(by: i%2 == 0 ? 1.6 : 0.75, at: anchor, size: size)
            let p = view.screen(world, size)
            precondition(hypot(p.x-anchor.x, p.y-anchor.y) < 0.000001)
            view.pan(CGPoint(x: -43,y: 81))
        }
        view.fit(editor.document.bounds, size)
        precondition(source == editor.document.marks)
        let fitted = view.project(editor.document.bounds, size)
        precondition(CGRect(origin: .zero, size: size).contains(fitted))
        print("PASS negative coordinates, projected bounds, 40 anchored zoom cycles, hit distance")
        let saved = try await store.save(editor.document, camera: view)
        let reopened = try BoardStore(root: root)
        let copy = try await reopened.load(initial.id)
        precondition(saved == copy && copy.marks == source && copy.camera == view)
        var second = BoardEditor(document: copy)
        second.beginMove(a.id)
        second.previewMove(CGPoint(x: 55, y: 20))
        second.cancel()
        precondition(second.document == copy && !second.canUndo)
        second.beginMove(a.id)
        second.previewMove(CGPoint(x: 75, y: 60))
        try second.finishMove()
        let moved = second.document.marks
        precondition(moved[0].id == a.id && moved[0].points[0] == CGPoint(x: 0,y: 10) && moved[1] == b)
        second.undo()
        precondition(second.document.marks == source)
        second.redo()
        precondition(second.document.marks == moved)
        let committed = try await reopened.save(second.document, camera: view)
        do { _ = try await store.save(copy, camera: view); fatalError("accepted stale save") }
        catch BoardFault.stale {}
        let cold = try await store.load(copy.id)
        let neighbor = try await store.load(other.id)
        let legacy = try Data(contentsOf: sentinel)
        precondition(cold == committed && cold.marks == moved && neighbor == other && legacy == Data([0,1,2]))
        print("PASS reopen, cancel, move, undo, redo, stale writer refusal, neighbor and legacy byte identity")
    }
}
