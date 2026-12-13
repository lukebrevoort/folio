// Dormant contract for a future raster adapter. Never feed an already
// scaled or rotated codec rectangle into this raw-coordinate interface.
struct RawPDFCrop {
    let width: Double
    let height: Double
    let pointsPerUnit: Double
    let clockwiseDegrees: Int
}

struct RasterPlan {
    struct Page: Equatable {
        let width: Int
        let height: Int
    }

    static let maxEdge = 8192
    static let maxPagePixels = 16 * 1024 * 1024
    static let maxTotalPixels = 64 * 1024 * 1024

    let pages: [Page]
    let pixels: Int

    // Validate the whole batch before the caller creates any bitmap.
    init(_ crops: [RawPDFCrop], pixelsPerPoint: Double) throws {
        guard !crops.isEmpty, pixelsPerPoint.isFinite, pixelsPerPoint > 0 else {
            throw TransferError.invalidPDF
        }
        guard crops.count <= PDFTransfer.maxPages else { throw TransferError.limit }

        func edge(_ length: Double, unit: Double) throws -> Int {
            guard length.isFinite, length > 0 else { throw TransferError.invalidPDF }
            let points = length * unit
            guard (1...4096).contains(points) else { throw TransferError.limit }
            let projected = (points * pixelsPerPoint).rounded(.up)
            guard let value = Int(exactly: projected), (1...Self.maxEdge).contains(value) else {
                throw TransferError.limit
            }
            return value
        }

        var result = [Page]()
        var total = 0
        for crop in crops {
            let unit = crop.pointsPerUnit
            guard unit.isFinite, unit > 0, crop.clockwiseDegrees.isMultiple(of: 90) else {
                throw TransferError.invalidPDF
            }
            let w = try edge(crop.width, unit: unit)
            let h = try edge(crop.height, unit: unit)
            let (area, overflow) = w.multipliedReportingOverflow(by: h)
            guard !overflow, area <= Self.maxPagePixels,
                  area <= Self.maxTotalPixels - total else { throw TransferError.limit }
            total += area
            let swap = !crop.clockwiseDegrees.isMultiple(of: 180)
            result.append(Page(width: swap ? h : w, height: swap ? w : h))
        }
        pages = result
        pixels = total
    }
}
