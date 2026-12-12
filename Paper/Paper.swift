import Foundation

enum PaperTemplate: String, CaseIterable {
    case blank, ruled, grid
    case dotGrid = "dot-grid"

    init(id: String?) {
        self = id.flatMap(Self.init(rawValue:)) ?? .blank
    }

    // Page-local points. Only the guide thickness depends on the backing scale.
    func guides(in size: CGSize, scale: CGFloat, visible: CGRect? = nil, emit: (CGRect) -> Void) {
        guard self != .blank, size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0, scale.isFinite, scale >= 1 else { return }
        let pitch: CGFloat = self == .ruled ? 32 : 24
        let hairline = 1 / scale
        let page = CGRect(origin: .zero, size: size)
        let clip = page.intersection((visible ?? page).insetBy(dx: -1, dy: -1))
        guard !clip.isEmpty else { return }
        func start(_ coordinate: CGFloat) -> CGFloat {
            max(pitch, (coordinate / pitch).rounded(.down) * pitch)
        }
        let columns = stride(from: start(clip.minX), to: clip.maxX, by: pitch)
        for y in stride(from: start(clip.minY), to: clip.maxY, by: pitch) {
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

/// Read-only placement from the writer. Its UIKit view remains viewport-sized.
struct PaperPlacement: Equatable {
    let size: CGSize
    let origin: CGPoint
    let scale: CGFloat

    func visible(in bounds: CGRect) -> CGRect {
        CGRect(x: (bounds.minX - origin.x) / scale, y: (bounds.minY - origin.y) / scale,
               width: bounds.width / scale, height: bounds.height / scale)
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
    var placement: PaperPlacement? {
        didSet { if oldValue != placement { setNeedsDisplay() } }
    }

    var template = PaperTemplate.blank {
        didSet {
            if oldValue != template { setNeedsDisplay() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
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
        let frame = placement ?? PaperPlacement(size: bounds.size, origin: .zero, scale: 1)
        context.clear(bounds)
        context.translateBy(x: frame.origin.x, y: frame.origin.y)
        context.scaleBy(x: frame.scale, y: frame.scale)
        let sheet = CGRect(origin: .zero, size: frame.size)
        context.clip(to: sheet)
        fill(palette.sheet)
        context.fill(sheet)
        // Avoid subpixel guide density on very large legacy sheets at Fit.
        guard frame.scale * contentScaleFactor * 24 >= 2 else { return }
        let dots = template == .dotGrid
        fill(dots ? palette.dot : palette.line)
        template.guides(in: frame.size, scale: max(1, contentScaleFactor * frame.scale),
                        visible: frame.visible(in: bounds)) { mark in
            if dots { context.fillEllipse(in: mark) }
            else { context.fill(mark) }
        }
    }
}
#endif
