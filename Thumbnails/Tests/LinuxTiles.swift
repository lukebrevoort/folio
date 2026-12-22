// Compiled only with the Linux PDF host and the unmodified OrganizerThumbnail
// class. Stand in for UIImage, UIKit/PencilKit/Core Graphics rasterization.
struct UIImage {
    let data: Data
    init?(data: Data) { self.data = data }
}

@MainActor
class UIImageView: UIView {
    var publish: ((Data?) -> Void)?
    var image: UIImage? { didSet { publish?(image?.data) } }
    var isAccessibilityElement = true
}

extension LinuxView.Mode {
    // The browser fixture applies aspect fit to the image bytes.
    static var scaleAspectFit: Self { .redraw }
}

// A blocking stand-in for a slow, already-started Apple raster. These
// observations do not decide which sheet runs or which result is displayed.
private final class RasterLog: @unchecked Sendable {
    static let shared = RasterLog()
    private let condition = NSCondition()
    private var starts = [String]()
    private var holdNext = false, waiting = false
    private var running = 0

    func enter(_ page: UUID) {
        condition.lock()
        defer { condition.unlock() }
        starts.append(page.uuidString)
        running += 1
        if holdNext {
            holdNext = false
            waiting = true
            while waiting {
                precondition(condition.wait(until: Date(timeIntervalSinceNow: 20)), "held test raster timed out")
            }
        }
    }

    func leave() {
        condition.withLock {
            running -= 1
            condition.broadcast()
        }
    }

    // The Linux process must outlive the Python raster's output pipe.
    // An empty actor call can complete while the draw is still running.
    func finish() -> Bool {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date(timeIntervalSinceNow: 20)
        while running != 0 {
            guard condition.wait(until: deadline) else { return false }
        }
        return true
    }

    func observe(_ action: String?) -> Message {
        condition.withLock {
            switch action {
            case "hold": holdNext = true
            case "resume":
                waiting = false
                holdNext = false
                condition.broadcast()
            default: break
            }
            return ["starts": starts, "waiting": waiting, "running": running]
        }
    }
}

extension ThumbnailRequest {
    static func raster(_ request: ThumbnailRequest, _ ink: Data) throws -> Data {
        RasterLog.shared.enter(request.page)
        defer { RasterLog.shared.leave() }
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
    var registered: (page: UUID, id: UUID)? { binding }

    func rendered() async -> String {
        await presentation?.scheduler.waitForIdle()
        await slot.finish()
        return image?.data.base64EncodedString() ?? ""
    }
}

@MainActor
enum TestTiles {
    private static var tiles = [Int: ExactNativeInstance]()
    static func update(_ module: FolioInkModule, _ request: Message) async throws -> Message? {
        if request["fixture"] as? String == "closeTiles" {
            for tile in tiles.values { tile.destroy() }
            tiles.removeAll()
            let done = await Task.detached { RasterLog.shared.finish() }.value
            return ["ok": done]
        }
        if request["fixture"] as? String == "rasterLog" {
            var report = RasterLog.shared.observe(request["action"] as? String)
            var bindings = [String: String]()
            for instance in tiles.values {
                if let pair = (instance.view as? OrganizerThumbnail)?.registered {
                    precondition(bindings.updateValue(pair.id.uuidString, forKey: pair.page.uuidString) == nil)
                }
            }
            report["bindings"] = bindings
            return report
        }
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
        // The mounted host has an independent image channel. It must be
        // able to deliver user input while the raster actor is still busy.
        if let version = request["observe"] as? Int {
            tile.publish = { bytes in
                let event: Message = ["number": number, "version": version, "png": bytes?.base64EncodedString() ?? ""]
                let data = try! JSONSerialization.data(withJSONObject: event)
                FileHandle(fileDescriptor: 3, closeOnDealloc: false).write(data + Data([10]))
            }
            tile.publish?(tile.image?.data)
            return ["ok": true]
        }
        return ["png": await tile.rendered()]
    }
}
