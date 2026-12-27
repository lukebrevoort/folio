#if os(iOS) && canImport(PencilKit)
import Foundation
import UIKit
import PencilKit

extension PDFExport {
    /// Bind the presentation to the originating Exact session, even when the
    /// same window goes on to host another writer during rendering.
    func sendToFiles(_ request: Request, from book: PDFNotebook, in context: ExactModuleContext,
                     admitted: @MainActor () -> Bool) async throws -> Bool {
        let view = context.sessionView as? UIView
        let window = view?.window
        return try await send(request, from: book, reader: .quartz, admitted: admitted,
                              render: Self.render) { file in
            guard let view, let window, context.sessionView === view, view.window === window,
                  window.windowScene?.activationState == .foregroundActive,
                  let presenter = window.rootViewController, presenter.viewIfLoaded?.window === window,
                  presenter.presentedViewController == nil, !presenter.isBeingDismissed else {
                throw PDFImportError.unavailable
            }
            return try await PDFCopyPicker().offer(file, on: presenter)
        }
    }

    private static func render(_ copy: Snapshot, at url: URL) async throws {
        guard let provider = CGDataProvider(data: copy.source as CFData),
              let source = CGPDFDocument(provider), !source.isEncrypted,
              source.numberOfPages == copy.sheets.count,
              let pdf = CGContext(url as CFURL, mediaBox: nil, nil)
        else { throw PDFImportError.unavailable }
        defer { pdf.closePDF() }

        for (index, sheet) in copy.sheets.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let page = source.page(at: index + 1) else { throw PDFImportError.mismatch }
                var box = CGRect(origin: .zero, size: sheet.size)
                pdf.beginPage(mediaBox: &box)
                defer { pdf.endPage() }

                // Keep the source page as PDF drawing commands. Only ink is rasterized.
                let m = sheet.sourceTransform
                pdf.saveGState()
                pdf.clip(to: box)
                pdf.concatenate(CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]))
                pdf.drawPDFPage(page)
                pdf.restoreGState()

                if sheet.ink.isEmpty { return }
                let drawing = try PKDrawing(data: sheet.ink)
                if drawing.strokes.isEmpty { return }
                let scale = min(2, 4096 / max(box.width, box.height))
                var image: CGImage?
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    image = drawing.image(from: box, scale: scale).cgImage
                }
                guard let image else { throw PDFImportError.unavailable }
                pdf.draw(image, in: box)
            }
            await Task.yield()
        }
    }
}
#endif
