import AppKit
import SwiftUI

@main struct WorkspaceCheck {
    @MainActor static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let store = try BoardStore(root: root)
        var doc = BoardDocument(title: "Orbital paths")
        for i in 0..<3 {
            let angle = Double(i) * Double.pi / 3
            var points = [CGPoint]()
            for j in 0...180 {
                let t = Double(j) * Double.pi / 90
                let x = cos(t) * 130
                let y = sin(t) * 46
                points.append(CGPoint(x: x * cos(angle) - y * sin(angle), y: x * sin(angle) + y * cos(angle)))
            }
            doc.marks.append(BoardMark(points: points, color: [.oxide, .teal, .ink][i]))
        }
        doc.marks.append(BoardMark(points: [.zero], color: .oxide))
        let book = UUID()
        let page = UUID()
        var linked = BoardEditor(document: doc)
        try linked.attach(
            BoardLink(book: book, page: page, region: CGRect(x: -141, y: -128, width: 282, height: 256)))
        let catalog = BoardCatalog(books: [.init(id: book, title: "Physics", pages: [UUID(), page])])
        let access = BoardAccess(catalog: catalog, jump: { _, _ in false })
        let ruler = BoardPrecision(mode: .line, snap: true)
        try linked.applyStroke(
            ruler.preview(
                [CGPoint(x: -126, y: 192), CGPoint(x: 102, y: 134)], color: .teal, scale: 1,
                marks: linked.document.marks)!)
        let box = CGRect(x: -140, y: -130, width: 280, height: 260)
        let item = try BoardObject(capturing: linked.document, in: box, title: "Orbit")
        var placement = ObjectPlacement(object: item, center: CGPoint(x: 400, y: 0))
        var target = BoardEditor(document: doc)
        let wide = CGSize(width: 1024, height: 600)
        let compact = CGSize(width: 320, height: 600)
        precondition(placement.position(.zero, camera: doc.camera, size: wide) == placement.center)
        let visible = placement.position(.zero, camera: doc.camera, size: compact)
        precondition(visible == CGPoint(x: 160, y: 0))
        placement.center = visible
        do {
            try placement.commit(to: &target, drag: .zero)
            fatalError("placed during contact")
        } catch BoardFault.invalid {}
        precondition(target.document == doc && !target.canUndo)
        try placement.commit(to: &target, drag: nil)
        precondition(
            Array(target.document.marks.dropFirst(doc.marks.count)).map(\.points)
                == item.preview(at: visible).map(\.points))
        print("PASS resize 1024 to 320, drag refusal, preview equals committed vectors")
        for mode in ["freehand", "line", "adjust", "frame", "place", "erase"] {
            let precision: BoardPrecision.Mode =
                mode == "adjust" ? .adjust : mode == "line" ? .line : .freehand
            for width in [1024, 320, 390, 760] {
                let content = BoardWorkspace(
                    store: store, editor: linked, camera: doc.camera, access: access, close: {},
                    selected: mode == "frame" ? Set(doc.marks.map(\.id)) : [],
                    input: BoardInput(
                        tool: mode == "frame" ? .lasso : mode == "erase" ? .erase : .draw,
                        precision: BoardPrecision(mode: precision, snap: precision == .adjust)),
                    placement: mode == "place"
                        ? ObjectPlacement(object: item, center: CGPoint(x: 0, y: -140)) : nil,
                    region: mode == "frame" ? box : nil
                )
                .frame(width: CGFloat(width), height: 768).tint(Color(cgColor: BoardRender.oxide))
                for scheme in [ColorScheme.light, .dark] {
                    let themed = content.environment(\.colorScheme, scheme)
                    guard let cg = ImageRenderer(content: themed).cgImage else { fatalError("render") }
                    let image = NSBitmapImageRep(cgImage: cg)
                    precondition(cg.width == width && cg.height == 768)
                    let data = image.representation(using: .png, properties: [:])!
                    let suffix = scheme == .dark ? "-dark" : ""
                    try data.write(to: root.appendingPathComponent("board-\(mode)-\(width)\(suffix).png"))
                }
            }
        }
    }
}
