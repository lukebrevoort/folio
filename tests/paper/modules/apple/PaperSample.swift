#if os(iOS)
import PencilKit
import UIKit

final class PaperSampleModule: ExactModule {
    override class var views: [String: ExactNativeFactory] {
        ["paper-sample": ExactNativeFactory(for: PaperSampleModule.self) { _, props, events in
            PaperSample(props: props, events: events)
        }]
    }
}

let exactModule: ExactModule.Type = PaperSampleModule.self

// Fixture only. A fixed synthetic stroke makes drift visible across template changes.
@MainActor private final class SamplePage: UIView {
    private let paper = PaperUnderlay(frame: .zero)
    private let ink = PKCanvasView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        for layer in [paper as UIView, ink] {
            layer.frame = bounds
            layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(layer)
        }
        ink.isOpaque = false
        ink.backgroundColor = .clear
        ink.isUserInteractionEnabled = false
        let points = (0...12).map { (i: Int) -> PKStrokePoint in
            let delta = CGFloat(i) * 24
            return PKStrokePoint(location: CGPoint(x: 72 + delta, y: 96 + delta),
                          timeOffset: Double(i) / 60, size: CGSize(width: 5, height: 5),
                          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        let path = PKStrokePath(controlPoints: points, creationDate: Date(timeIntervalSince1970: 0))
        ink.drawing = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .systemOrange), path: path)])
    }

    required init?(coder: NSCoder) { nil }

    func select(_ id: String?) {
        let before = ink.drawing
        let archive = before.dataRepresentation()
        let frame = ink.frame
        paper.template = PaperTemplate(id: id)
        precondition(ink.frame == frame && paper.frame == frame)
        precondition(ink.drawing.strokes.first?.path.map(\.location) == before.strokes.first?.path.map(\.location))
        precondition(ink.drawing.dataRepresentation() == archive)
    }
}

private final class PaperSample: ExactNativeInstance {
    private let page: SamplePage

    init(props: [String: String], events: ExactNativeEvents) {
        page = MainActor.assumeIsolated {
            let page = SamplePage(frame: .zero)
            page.select(props["templateId"])
            return page
        }
        super.init(events: events)
    }

    override var view: ExactNativeView { page }

    override func setProps(_ props: [String: String]) throws {
        MainActor.assumeIsolated { page.select(props["templateId"]) }
    }
}
#else
let exactModule: ExactModule.Type = ExactModule.self
#endif
