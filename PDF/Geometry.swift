import Foundation

enum PDFImportError: Error {
    case unavailable, unsupported, limit, mismatch
}

/// Unrotated, lower-left PDF coordinates. The crop may start away from (0,0).
struct PDFGeometry: Codable, Equatable, Sendable {
    let crop: CGRect
    let clockwise: Int

    init(media: CGRect, crop: CGRect, rotation: Int, userUnit: CGFloat = 1) throws {
        guard userUnit == 1, rotation.isMultiple(of: 90) else { throw PDFImportError.unsupported }
        for box in [media, crop] {
            guard box.size.width > 0, box.size.height > 0,
                  [box.minX, box.minY, box.maxX, box.maxY].allSatisfy({ abs($0) <= 1_000_000 })
            else { throw PDFImportError.limit }
        }
        let visible = media.intersection(crop)
        guard !visible.isNull, (1...4096).contains(visible.width), (1...4096).contains(visible.height)
        else { throw PDFImportError.limit }
        self.crop = visible
        clockwise = (rotation % 360 + 360) % 360
    }

    var paperSize: CGSize {
        clockwise.isMultiple(of: 180) ? crop.size : CGSize(width: crop.height, height: crop.width)
    }

    /// Folio ink stays in top-left paper points. Zoom and pan belong to PaperViewport.
    func paperPoint(_ pdf: CGPoint) -> CGPoint {
        let x = pdf.x - crop.minX, y = pdf.y - crop.minY
        switch clockwise {
        case 0:   return CGPoint(x: x, y: crop.height - y)
        case 90:  return CGPoint(x: y, y: x)
        case 180: return CGPoint(x: crop.width - x, y: y)
        default:  return CGPoint(x: crop.height - y, y: crop.width - x)
        }
    }

    func pdfPoint(_ paper: CGPoint) -> CGPoint {
        let x = paper.x, y = paper.y
        switch clockwise {
        case 0:   return CGPoint(x: crop.minX + x, y: crop.maxY - y)
        case 90:  return CGPoint(x: crop.minX + y, y: crop.minY + x)
        case 180: return CGPoint(x: crop.maxX - x, y: crop.minY + y)
        default:  return CGPoint(x: crop.maxX - y, y: crop.maxY - x)
        }
    }
}
