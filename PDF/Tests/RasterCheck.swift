@main
enum RasterCheck {
    static func main() throws {
        func crop(_ w: Double, _ h: Double, unit: Double = 1, angle: Int = 0) -> RawPDFCrop {
            RawPDFCrop(width: w, height: h, pointsPerUnit: unit, clockwiseDegrees: angle)
        }
        var accepted = 0
        var rejected = 0
        // Stand in for the caller's bitmap allocation. No pixels are allocated.
        var allocations = 0
        func request(_ crops: [RawPDFCrop], _ scale: Double) throws -> RasterPlan {
            let plan = try RasterPlan(crops, pixelsPerPoint: scale)
            allocations += plan.pages.count
            return plan
        }
        func refuse(_ crops: [RawPDFCrop], _ error: TransferError, scale: Double = 1) throws {
            let before = allocations
            do {
                _ = try request(crops, scale)
                fatalError("unexpected raster plan")
            } catch let actual as TransferError where actual == error {
                precondition(allocations == before)
                rejected += 1
            }
        }

        for angle in [0, 90, 180, 270, -90, 450] {
            let plan = try request([crop(10.25, 20, unit: 2, angle: angle)], 1.5)
            let upright = angle == 0 || angle == 180
            precondition(plan.pages == [.init(width: upright ? 31 : 60, height: upright ? 60 : 31)])
            precondition(plan.pixels == 1860)
            accepted += 1
        }
        let wide = try request([crop(2048, 512, unit: 2)], 2)
        precondition(wide.pages == [.init(width: 8192, height: 2048)])
        precondition(wide.pixels == 16_777_216)
        accepted += 1

        let batch = Array(repeating: crop(4096, 4096), count: 4)
        let full = try request(batch, 1)
        precondition(full.pixels == 67_108_864 && full.pages.count == 4)
        accepted += 1
        try refuse(batch + [crop(1, 1)], .limit)
        try refuse([crop(4096, 4096)], .limit, scale: 1.0001)
        try refuse([crop(4096, 1)], .limit, scale: 2.0001)
        try refuse([crop(2049, 1, unit: 2)], .limit)
        try refuse([crop(1, 1, unit: 0.5)], .limit)
        try refuse([crop(2, 1, unit: .greatestFiniteMagnitude)], .limit)
        try refuse([crop(2, 1)], .limit, scale: .greatestFiniteMagnitude)
        try refuse([crop(1, 1)], .limit, scale: 1e30)
        try refuse([crop(1, 1, angle: 45)], .invalidPDF)
        try refuse([], .invalidPDF)
        try refuse(Array(repeating: crop(1, 1), count: 101), .limit)
        for value in [Double.nan, .infinity, -.infinity, 0, -1] {
            try refuse([crop(value, 10)], .invalidPDF)
            try refuse([crop(10, value)], .invalidPDF)
            try refuse([crop(10, 10, unit: value)], .invalidPDF)
            try refuse([crop(10, 10)], .invalidPDF, scale: value)
        }
        precondition(accepted == 8 && rejected == 31 && allocations == 11)
        print("PASS raster plan: 8 accepted, 31 refused, zero allocation calls on refusal")
    }
}
