import Foundation

enum PaperTemplate: String, CaseIterable {
    case blank, ruled, grid
    case dotGrid = "dot-grid"

    init(id: String?) {
        self = id.flatMap(Self.init(rawValue:)) ?? .blank
    }

    // Page-local points. Only the guide thickness depends on the backing scale.
    func guides(in size: CGSize, scale: CGFloat, emit: (CGRect) -> Void) {
        guard self != .blank, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0, scale.isFinite, scale >= 1 else { return }
        let pitch: CGFloat = self == .ruled ? 32 : 24
        let hairline = 1 / scale
        let columns = stride(from: pitch, to: size.width, by: pitch)
        for y in stride(from: pitch, to: size.height, by: pitch) {
            if self == .dotGrid {
                for x in columns {
                    emit(CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                }
            } else {
                emit(CGRect(x: 0, y: y, width: size.width, height: hairline))
            }
        }
        if self == .grid {
            for x in columns {
                emit(CGRect(x: x, y: 0, width: hairline, height: size.height))
            }
        }
    }
}

struct PaperPalette {
    let sheet: Int
    let line: Int
    let dot: Int

    static let light = PaperPalette(sheet: 0xfffcf2, line: 0xbac6cb, dot: 0x899ca5)
    static let dark = PaperPalette(sheet: 0x262b27, line: 0x485550, dot: 0x738681)
}

#if os(iOS)
import UIKit

final class PaperUnderlay: UIView {
    var template = PaperTemplate.blank {
        didSet {
            if oldValue != template { setNeedsDisplay() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        contentMode = .redraw
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) {
            (view: PaperUnderlay, _: UITraitCollection) in view.setNeedsDisplay()
        }
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let palette: PaperPalette = traitCollection.userInterfaceStyle == .dark ? .dark : .light
        func fill(_ rgb: Int) {
            context.setFillColor(red: CGFloat(rgb >> 16) / 255,
                                 green: CGFloat((rgb >> 8) & 255) / 255,
                                 blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        context.clip(to: bounds)
        fill(palette.sheet)
        context.fill(bounds)
        let dots = template == .dotGrid
        fill(dots ? palette.dot : palette.line)
        template.guides(in: bounds.size, scale: contentScaleFactor) { mark in
            if dots { context.fillEllipse(in: mark) }
            else { context.fill(mark) }
        }
    }
}
#endif
