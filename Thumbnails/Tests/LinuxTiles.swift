// Compiled only with the Linux PDF host and the unmodified OrganizerThumbnail
// class. Stand in for UIImage, UIKit/PencilKit/Core Graphics rasterization.
struct UIImage {
    let data: Data
    init?(data: Data) { self.data = data }
}

@MainActor
class UIImageView: UIView {
    var image: UIImage?
    var isAccessibilityElement = true
}

extension LinuxView.Mode {
    // The browser fixture applies aspect fit to the image bytes.
    static var scaleAspectFit: Self { .redraw }
}

extension ThumbnailRequest {
    static func raster(_ request: ThumbnailRequest, _ ink: Data) throws -> Data {
        let marks = try Marks.read(ink)
        let bounds = marks.reduce(CGRect.null) { $0.union($1.box) }
        let (frame, scale) = try request.fit(ink: bounds)
        let boxes: [[Any]] = try marks.map { mark in
            guard let rgb = Int(mark.ink), (0...0xffffff).contains(rgb) else { throw PDFImportError.mismatch }
            let rect = mark.box.offsetBy(dx: -frame.minX, dy: -frame.minY)
            return [rgb, Double(rect.minX * scale), Double(rect.minY * scale),
                    Double(rect.maxX * scale), Double(rect.maxY * scale)]
        }
        var data: Message = ["marks": boxes, "scale": Double(scale),
                             "extent": [Double(frame.width * scale), Double(frame.height * scale)]]
        if let sheet = request.sheet, let source = request.source {
            data["source"] = source.base64EncodedString()
            data["sheet"] = sheet.sourceIndex
        }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-B", "Thumbnails/Tests/raster.py"]
        process.standardInput = input
        process.standardOutput = output
        let bytes = try JSONSerialization.data(withJSONObject: data)
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: bytes)
        try input.fileHandleForWriting.close()
        let result = try output.fileHandleForReading.readToEnd()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let result, !result.isEmpty else { throw PDFImportError.mismatch }
        return result
    }
}

// Wait for the actual serial renderer. No timing assumption about a paint.
extension ThumbnailSlot {
    func finish() async { await task?.value }
}
extension OrganizerThumbnail {
    func rendered() async -> String {
        await slot.finish()
        return image?.data.base64EncodedString() ?? ""
    }
}

@MainActor
enum TestTiles {
    private static var tiles = [Int: ExactNativeInstance]()
    static func update(_ module: FolioInkModule, _ request: Message) async throws -> Message? {
        guard let number = request["number"] as? Int else { return nil }
        if request["fixture"] as? String == "retireTile" {
            tiles.removeValue(forKey: number)?.destroy()
            return ["ok": true]
        }
        guard request["fixture"] as? String == "tile", let props = request["props"] as? [String:String] else { return nil }
        let instance: ExactNativeInstance
        if let old = tiles[number] {
            instance = old
            try instance.setProps(props)
        } else {
            instance = try FolioInkModule.views["folio-thumbnail"]!.make(module, props)
            tiles[number] = instance
        }
        let tile = instance.view as! OrganizerThumbnail
        precondition(!tile.isAccessibilityElement && !tile.isUserInteractionEnabled)
        if let next = request["replace"] as? [String:String] { try instance.setProps(next) }
        if request["destroy"] as? Bool == true {
            instance.destroy()
            try instance.setProps(props)
            tiles[number] = nil
        }
        return ["png": await tile.rendered()]
    }
}
