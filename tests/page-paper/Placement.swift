import Foundation

@main
struct PlacementCheck {
    static func main() {
        var viewport = PaperViewport(pageID: UUID(), paper: CGSize(width: 1024, height: 1366),
                                     size: CGSize(width: 768, height: 800))!
        func check(_ frame: PaperViewport.Frame) {
            let paper = PaperPlacement(size: frame.paper, origin: frame.viewPoint(.zero), scale: frame.scale)
            let visible = paper.visible(in: CGRect(origin: .zero, size: frame.size))
            let center = frame.paperPoint(CGPoint(x: frame.size.width / 2, y: frame.size.height / 2))
            precondition(abs(visible.midX - center.x) < 0.0001 && abs(visible.midY - center.y) < 0.0001)
            var dots = [CGRect]()
            PaperTemplate.dotGrid.guides(in: paper.size, scale: 2, visible: visible) { dots.append($0) }
            var count = 0
            PaperTemplate.dotGrid.guides(in: frame.paper, scale: 2) { mark in
                if visible.intersects(mark) {
                    precondition(dots.contains(mark))
                    count += 1
                }
            }
            precondition(count > 0)
        }
        check(viewport.frame)
        let gesture = viewport.begin()
        viewport.sample(gesture, scale: 2.5, offset: CGPoint(x: 345.75, y: 128.5))
        check(viewport.frame)
        viewport.end(gesture, cancelled: false)
        viewport.resize(to: CGSize(width: 1000, height: 640))
        check(viewport.frame)
        viewport.reset()
        check(viewport.frame)
        print("PASS visible guides at fit, fractional pan and zoom, rotation and reset")
    }
}
