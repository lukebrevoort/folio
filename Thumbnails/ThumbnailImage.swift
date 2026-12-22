#if os(iOS)
import UIKit
import PencilKit

extension ThumbnailRequest {
    /// Use a private Core Graphics document, never the writer's live PDFKit page.
    static func raster(_ request: ThumbnailRequest, _ ink: Data) throws -> Data {
        try autoreleasepool {
            let drawing = ink.isEmpty ? PKDrawing() : try PKDrawing(data: ink)
            guard drawing.strokes.count <= 20_000 else { throw PDFImportError.limit }
            let (frame, scale) = try request.fit(ink: drawing.bounds)
            let extent = CGSize(width: frame.width * scale, height: frame.height * scale)
            let size = CGSize(width: max(1, ceil(extent.width)), height: max(1, ceil(extent.height)))
            guard size.width <= 160, size.height <= 200 else { throw PDFImportError.limit }
            let rect = CGRect(origin: .zero, size: extent)
            var backdrop: ((CGContext) -> Void)?
            if let sheet = request.sheet {
                guard let bytes = request.source, let provider = CGDataProvider(data: bytes as CFData),
                      let doc = CGPDFDocument(provider), !doc.isEncrypted,
                      let page = doc.page(at: sheet.sourceIndex + 1) else { throw PDFImportError.unsupported }
                let map = page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true)
                guard sheet.geometry.matchesBackground(size: extent, map: { $0.applying(map) }) else {
                    throw PDFImportError.mismatch
                }
                backdrop = { context in
                    context.saveGState()
                    context.clip(to: rect)
                    context.translateBy(x: 0, y: extent.height)
                    context.scaleBy(x: 1, y: -1)
                    context.concatenate(map)
                    withExtendedLifetime(doc) { context.drawPDFPage(page) }
                    context.restoreGState()
                }
            }
            try Task.checkCancellation()
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            return UIGraphicsImageRenderer(size: size, format: format).pngData { output in
                output.cgContext.setFillColor(gray: 1, alpha: 1)
                output.cgContext.fill(CGRect(origin: .zero, size: size))
                backdrop?(output.cgContext)
                drawing.image(from: frame, scale: scale).draw(in: rect)
            }
        }
    }
}

@MainActor
final class OrganizerThumbnail: UIImageView {
    private let slot = ThumbnailSlot()

    private weak var presentation: OrganizerPresentation?
    private var binding: (page: UUID, id: UUID)?

    func bind(page: UUID, in presentation: OrganizerPresentation, current: @escaping @MainActor () -> ThumbnailBook?) {
        isAccessibilityElement = false
        isUserInteractionEnabled = false
        contentMode = .scaleAspectFit
        let id = presentation.scheduler.bind(page, slot: slot, current: current, draw: { try ThumbnailRequest.raster($0, $1) }) { [weak self] data in
            self?.image = data.flatMap { UIImage(data: $0) }
        }
        if let id {
            self.presentation = presentation
            binding = (page, id)
            presentation.bound(page, id: id)
        }
    }

    func retire() {
        if let binding { presentation?.release(binding.page, id: binding.id) }
        binding = nil
        presentation = nil
        slot.cancel()
        image = nil
    }
}
#endif
