import Foundation

/// A background belongs to one open PDF. It never owns the writer or a copy of its ink.
@MainActor
final class PDFUnderlay {
    struct Binding: Equatable {
        let page: PDFNotebook.Page
        let visit: UUID
        fileprivate let canvas = UUID()
    }

    struct Placement: Equatable {
        let binding: Binding
        let frame: PaperViewport.Frame
        fileprivate let layout = UUID()

        /// Full paper in surface coordinates, including the part outside the viewport.
        var paperRect: CGRect {
            CGRect(origin: frame.viewPoint(.zero),
                   size: CGSize(width: frame.paper.width * frame.scale, height: frame.paper.height * frame.scale))
        }

        var visibleRect: CGRect { paperRect.intersection(CGRect(origin: .zero, size: frame.size)) }

        func viewPoint(forPDF point: CGPoint) -> CGPoint {
            frame.viewPoint(binding.page.geometry.paperPoint(point))
        }

        func paperPoint(at point: CGPoint) -> CGPoint? {
            guard visibleRect.contains(point) else { return nil }
            return frame.paperPoint(point)
        }

        /// Quartz targets the full paper in lower-left coordinates. Check its transform
        /// against the top-left ink projection before allowing any pixels to be drawn.
        func matchesQuartz(_ map: (CGPoint) -> CGPoint) -> Bool {
            binding.page.geometry.matchesBackground(size: paperRect.size, map: map)
        }
    }

    private let package: UUID
    private let pages: [PDFNotebook.Page]
    private weak var writer: InkNotebook?
    private var current: Binding?
    private var layout: UUID?

    init(_ notebook: PDFNotebook) {
        package = notebook.package
        pages = notebook.pages
        writer = notebook.writer
    }

    /// Issue once at canvas installation, including same-page canvas replacement.
    func bind(book: UUID, pageID: UUID, visit: UUID) -> Binding? {
        guard package == book, let writer, writer.paperSession == visit, writer.active == pageID,
              writer.pages.snapshot(for: pageID) != nil, let page = pages.first(where: { $0.id == pageID })
        else { return nil }
        let binding = Binding(page: page, visit: visit)
        current = binding
        layout = nil
        return binding
    }

    func detach(_ binding: Binding) {
        guard binding == current else { return }
        current = nil
        layout = nil
    }

    /// Only the current canvas may issue a placement. A late callback from a replaced
    /// canvas must not invalidate the new one, even on the same page and visit.
    func place(_ binding: Binding, in viewport: PaperViewport) -> Placement? {
        guard owns(binding) else { return nil }
        layout = nil
        guard viewport.pageID == binding.page.id, viewport.frame.paper == binding.page.geometry.paperSize
        else { return nil }
        let placement = Placement(binding: binding, frame: viewport.frame)
        guard !placement.visibleRect.isEmpty else { return nil }
        layout = placement.layout
        return placement
    }

    /// Sample the actual canvas again at draw time. A fresh layout identifier alone
    /// cannot distinguish a newly submitted, pre-rotation viewport from current bounds.
    func accepts(_ placement: Placement, live: PaperViewport) -> Bool {
        placement.layout == layout && owns(placement.binding) &&
            live.pageID == placement.binding.page.id && live.frame == placement.frame
    }

    private func owns(_ binding: Binding) -> Bool {
        binding == current && writer?.active == binding.page.id && writer?.paperSession == binding.visit
    }
}

extension PDFGeometry {
    /// Confirm all four corners in top-left paper coordinates. The source
    /// transform is local to the full crop, before the view origin is added.
    func matchesBackground(size: CGSize, map: (CGPoint) -> CGPoint) -> Bool {
        let scale = size.width / paperSize.width
        guard scale.isFinite, scale > 0, abs(paperSize.height * scale - size.height) <= 0.01 else { return false }
        for x in [crop.minX, crop.maxX] {
            for y in [crop.minY, crop.maxY] {
                let source = CGPoint(x: x, y: y)
                let target = map(source), expected = paperPoint(source)
                guard abs(target.x - expected.x * scale) <= 0.01,
                      abs(size.height - target.y - expected.y * scale) <= 0.01 else { return false }
            }
        }
        return true
    }
}
