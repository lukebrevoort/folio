#if canImport(PDFKit) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import PDFKit

/// One per open PDF. The caller supplies a surface-local, top-left drawing context
/// below the clear PencilKit canvas. No second scroller or gesture recognizer.
@MainActor
final class PDFKitRenderer {
    let underlay: PDFUnderlay
    private let document: PDFDocument

    init(_ notebook: PDFNotebook) throws {
        guard let source = PDFDocument(data: notebook.source), !source.isLocked, !source.isEncrypted,
              source.pageCount == notebook.pages.count else { throw PDFImportError.unsupported }
        document = source
        underlay = PDFUnderlay(notebook)
    }

    func draw(_ placement: PDFUnderlay.Placement, live: PaperViewport, in context: CGContext) throws {
        guard underlay.accepts(placement, live: live),
              let page = document.page(at: placement.binding.page.sourceIndex),
              let ref = page.pageRef else { throw PDFImportError.mismatch }

        // getDrawingTransform already applies the PDF's /Rotate. A second rotation
        // or fitting just the visible slice would move the paper relative to the ink.
        let rect = placement.paperRect
        let map = ref.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: rect.size),
                                          rotate: 0, preserveAspectRatio: true)
        guard placement.matchesQuartz({ $0.applying(map) }) else { throw PDFImportError.mismatch }

        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: placement.visibleRect)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(placement.visibleRect)
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.concatenate(map)
        context.drawPDFPage(ref)
    }
}
#endif
