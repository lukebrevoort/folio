import Foundation

// Only the platform renderer and Files picker are doubles. Exercise the
// production writer, snapshot validation, staging, cancellation and cleanup.
@MainActor enum TestExport {
    static var cancel = false
    static var onRender: (@MainActor () -> Void)?
    static var renders = 0, offers = 0, copies = 0
    static var stage: URL?

    static func update(_ instance: ExactNativeInstance?, _ request: [String: Any]) -> [String: Any]? {
        switch request["fixture"] as? String {
        case "exportEvents":
            return ["renders": renders, "offers": offers, "copies": copies,
                    "clean": stage.map { !FileManager.default.fileExists(atPath: $0.path) } ?? true]
        case "cancelPicker":
            cancel = true
        case "retireDuringRender":
            guard let instance else { return ["ok": false] }
            onRender = { instance.destroy() }
        default: return nil
        }
        return ["ok": true]
    }

    struct Layer: Encodable {
        let asset: UUID?
        let sourceIndex: Int
        let size: CGSize
        let matrix: [CGFloat]
        let marks: [Mark]
        let paper: String?
        let origin: CGPoint
    }

    static func render(_ copy: PDFExport.Snapshot, at url: URL) throws {
        renders += 1
        stage = url.deletingLastPathComponent()
        let layers = try copy.sheets.map {
            Layer(asset: $0.asset, sourceIndex: $0.sourceIndex, size: $0.size, matrix: $0.sourceTransform,
                  marks: try Marks.read($0.ink), paper: $0.paper?.rawValue, origin: $0.origin)
        }
        let assets = Array(copy.assets)
        let sizes = assets.map { [$0.key.uuidString, String($0.value.bytes.count)] }
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-B", "PDF/Export/Tests/compose.py", url.path,
                             String(decoding: try JSONEncoder().encode(layers), as: UTF8.self),
                             String(decoding: try JSONEncoder().encode(sizes), as: UTF8.self)]
        process.standardInput = input
        try process.run()
        for (_, asset) in assets {
            try input.fileHandleForWriting.write(contentsOf: asset.bytes)
        }
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PDFImportError.unavailable }
        onRender?()
        onRender = nil
    }
}

extension PDFExport {
    func sendToFiles(_ request: Request, from book: PDFNotebook, in context: ExactModuleContext,
                     admitted: @MainActor () -> Bool) async throws -> Bool {
        try await send(request, from: book, reader: testReader, admitted: admitted,
                       render: { try TestExport.render($0, at: $1) }, present: picker(context))
    }

    func sendToFiles(_ request: Request, from writer: InkNotebook, owner: NotebookRoutes.Page,
                     size: CGSize, mixed: [UUID: PDFNotebook] = [:], in context: ExactModuleContext,
                     admitted: @MainActor () -> Bool) async throws -> Bool {
        try await send(request, from: writer, owner: owner, size: size, mixed: mixed, reader: testReader, admitted: admitted,
                       bounds: { data in
                           let box = try Marks.read(data).reduce(CGRect.null) { $0.union($1.box) }
                           return box.isNull ? nil : box
                       }, render: { try TestExport.render($0, at: $1) }, present: picker(context))
    }

    private func picker(_ context: ExactModuleContext) -> @MainActor (URL) async throws -> Bool {
        let fm = FileManager.default, root = context.data
        precondition(fm.fileExists(atPath: root.appendingPathComponent(".synthetic-test").path))
        return { file in
            TestExport.offers += 1
            if TestExport.cancel {
                TestExport.cancel = false
                return false
            }
            // Local provider only. A collision exercises a real copy refusal.
            let files = root.deletingLastPathComponent().appendingPathComponent("Files", isDirectory: true)
            try fm.createDirectory(at: files, withIntermediateDirectories: true)
            try fm.copyItem(at: file, to: files.appendingPathComponent("Annotated.pdf"))
            TestExport.copies += 1
            return true
        }
    }
}
