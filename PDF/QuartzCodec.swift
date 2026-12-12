#if canImport(CoreGraphics)
import CoreGraphics
import Foundation

struct QuartzCodec: PDFCodec {
    private func open(_ file: URL) throws -> CGPDFDocument {
        guard let doc = CGPDFDocument(file as CFURL) else { throw TransferError.invalidPDF }
        guard !doc.isEncrypted else { throw TransferError.encrypted }
        guard doc.numberOfPages <= PDFTransfer.maxPages else { throw TransferError.limit }
        return doc
    }

    func inspect(_ file: URL) throws -> [PDFSheet] {
        let doc = try open(file)
        return try (0..<doc.numberOfPages).map { i in
            guard let page = doc.page(at: i + 1) else { throw TransferError.invalidPDF }
            let crop = page.getBoxRect(.cropBox)
            return PDFSheet(width: crop.width, height: crop.height,
                            rotation: (Int(page.rotationAngle) % 360 + 360) % 360)
        }
    }

    func render(_ source: URL, pages: [OutputSheet], to output: URL) throws {
        let doc = try open(source)
        guard let ctx = CGContext(output as CFURL, mediaBox: nil, nil) else {
            throw TransferError.verification
        }
        defer { ctx.closePDF() }
        for item in pages {
            try Task.checkCancellation()
            guard let page = doc.page(at: item.index + 1) else { throw TransferError.invalidPDF }
            var box = CGRect(x: 0, y: 0, width: item.frame.width, height: item.frame.height)
            ctx.beginPage(mediaBox: &box)
            ctx.saveGState()
            ctx.clip(to: box)
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: box, rotate: 0,
                                                     preserveAspectRatio: true))
            ctx.drawPDFPage(page)
            ctx.restoreGState()
            ctx.setStrokeColor(red: 0, green: 0, blue: 1, alpha: 1)
            ctx.setLineWidth(4)
            for line in item.lines {
                ctx.move(to: CGPoint(x: line.x1, y: box.height - line.y1))
                ctx.addLine(to: CGPoint(x: line.x2, y: box.height - line.y2))
                ctx.strokePath()
            }
            ctx.endPage()
        }
    }
}
#endif
