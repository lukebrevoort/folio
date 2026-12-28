#if os(iOS) && canImport(PencilKit)
import Foundation
import UIKit
import PencilKit

extension PDFExport {
    /// Bind the presentation to the originating Exact session, even when the
    /// same window goes on to host another writer during rendering.
    func sendToFiles(_ request: Request, from book: PDFNotebook, in context: ExactModuleContext,
                     admitted: @MainActor () -> Bool) async throws -> Bool {
        try await send(request, from: book, reader: .quartz, admitted: admitted,
                       render: Self.render, present: picker(context))
    }

    func sendToFiles(_ request: Request, from writer: InkNotebook, owner: NotebookRoutes.Page,
                     size: CGSize, in context: ExactModuleContext,
                     admitted: @MainActor () -> Bool) async throws -> Bool {
        try await send(request, from: writer, owner: owner, size: size, reader: .quartz, admitted: admitted,
                       bounds: { data in
                           if data.isEmpty { return nil }
                           let drawing = try PKDrawing(data: data)
                           return drawing.strokes.isEmpty ? nil : drawing.bounds
                       }, render: Self.render, present: picker(context))
    }

    private func picker(_ context: ExactModuleContext) -> @MainActor (URL) async throws -> Bool {
        let view = context.sessionView as? UIView
        let window = view?.window
        return { file in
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
        var source: CGPDFDocument?
        if copy.sourcePageCount > 0 {
            guard let provider = CGDataProvider(data: copy.source as CFData),
                  let document = CGPDFDocument(provider), !document.isEncrypted,
                  document.numberOfPages == copy.sourcePageCount else { throw PDFImportError.unavailable }
            source = document
        }
        guard let pdf = CGContext(url as CFURL, mediaBox: nil, nil)
        else { throw PDFImportError.unavailable }
        defer { pdf.closePDF() }

        for sheet in copy.sheets {
            try Task.checkCancellation()
            try autoreleasepool {
                var box = CGRect(origin: .zero, size: sheet.size)
                pdf.beginPage(mediaBox: &box)
                defer { pdf.endPage() }

                if let style = sheet.paper {
                    // PaperPattern and PencilKit share a top-left origin.
                    let frame = PaperViewport.Frame(scale: 1, offset: sheet.origin, size: sheet.size, paper: sheet.size)
                    guard let pattern = PaperPattern(style: style, frame: frame) else { throw PDFImportError.mismatch }
                    pdf.setFillColor(CGColor(gray: 1, alpha: 1))
                    pdf.fill(box)
                    pdf.saveGState()
                    pdf.translateBy(x: 0, y: box.height)
                    pdf.scaleBy(x: 1, y: -1)
                    pattern.draw(in: pdf, dark: false)
                    pdf.restoreGState()
                } else {
                    guard let page = source?.page(at: sheet.sourceIndex + 1) else { throw PDFImportError.mismatch }
                    // Keep the source page as PDF drawing commands. Only ink is rasterized.
                    let m = sheet.sourceTransform
                    pdf.saveGState()
                    pdf.clip(to: box)
                    pdf.concatenate(CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]))
                    pdf.drawPDFPage(page)
                    pdf.restoreGState()
                }

                if sheet.ink.isEmpty { return }
                let drawing = try PKDrawing(data: sheet.ink)
                if drawing.strokes.isEmpty { return }
                let scale = min(2, 4096 / max(box.width, box.height))
                var image: CGImage?
                UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                    image = drawing.image(from: CGRect(origin: sheet.origin, size: sheet.size), scale: scale).cgImage
                }
                guard let image else { throw PDFImportError.unavailable }
                pdf.draw(image, in: box)
            }
            await Task.yield()
        }
    }
}
#endif
