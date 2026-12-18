import Foundation

enum TransferError: Error {
    case invalidPDF, encrypted, limit, invalidSelection, invalidInk, changed, verification
}

// Dimensions in PDF points before clockwise page rotation.
struct PDFSheet: Codable, Equatable {
    let width: Double
    let height: Double
    let rotation: Int

    var displayed: PDFSheet {
        let swap = rotation == 90 || rotation == 270
        return PDFSheet(width: swap ? height : width, height: swap ? width : height, rotation: 0)
    }
}

// Synthetic blue lines, in displayed crop-box points from the top left.
struct InkLine: Codable {
    let x1, y1, x2, y2: Double
}

struct OutputSheet: Codable {
    let index: Int
    let frame: PDFSheet
    let lines: [InkLine]
}

protocol PDFCodec {
    func inspect(_ file: URL) throws -> [PDFSheet]
    func render(_ source: URL, pages: [OutputSheet], to output: URL) throws
}

struct ImportedPDF {
    struct Page: Codable {
        let id: UUID
        let index: Int
        let sheet: PDFSheet
    }
    let file: URL
    let pages: [Page]
    fileprivate let snapshot: Data

    func fingerprint(using hash: (Data) throws -> Data) rethrows -> Data { try hash(snapshot) }
}

// Call on a serial worker with a private, app-owned directory. Publication
// is the only commit point. No user-provided path is ever a destination.
struct PDFTransfer {
    static let maxPages = 100
    static let maxManifestBytes = 64 * 1024
    static let maxBytes = 16 * 1024 * 1024
    // Sum of crop areas at 72 dpi, rounding each edge up. This bounds
    // nominal page geometry, not the cost of decoding PDF contents.
    static let maxArea = 64 * 1024 * 1024
    let directory: URL
    let codec: any PDFCodec
    var checkpoint: () throws -> Void = { try Task.checkCancellation() }

    private func read(_ url: URL) throws -> Data {
        try checkpoint()
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize,
              (0...Self.maxBytes).contains(size) else {
            throw TransferError.limit
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var bytes = Data()
        while true {
            try checkpoint()
            // Probe one extra byte for growth, even at the exact limit.
            let remaining = size - bytes.count
            guard let chunk = try handle.read(upToCount: min(65536, remaining + 1)),
                  !chunk.isEmpty else { break }
            guard chunk.count <= remaining else { throw TransferError.limit }
            bytes.append(chunk)
        }
        guard bytes.count == size, bytes.starts(with: Data("%PDF-".utf8)),
              bytes.suffix(1024).range(of: Data("%%EOF".utf8)) != nil else {
            throw TransferError.invalidPDF
        }
        return bytes
    }

    private func publish(_ build: (URL) throws -> Void) throws -> URL {
        try checkpoint()
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let scratch = directory.appendingPathComponent(".pending-" + id)
        let final = directory.appendingPathComponent(id)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        try build(scratch)
        try checkpoint()
        try fm.moveItem(at: scratch, to: final)
        return final
    }

    private func inspectImport(_ file: URL) throws -> [PDFSheet] {
        let sheets = try codec.inspect(file)
        guard !sheets.isEmpty else { throw TransferError.invalidPDF }
        guard sheets.count <= Self.maxPages else { throw TransferError.limit }
        var remaining = Self.maxArea
        for sheet in sheets {
            try checkpoint()
            guard (1...4096).contains(sheet.width), (1...4096).contains(sheet.height),
                  [0, 90, 180, 270].contains(sheet.rotation) else { throw TransferError.invalidPDF }
            let area = Int(sheet.width.rounded(.up)) * Int(sheet.height.rounded(.up))
            guard area <= remaining else { throw TransferError.limit }
            remaining -= area
        }
        return sheets
    }

    // Only the isolated notebook adapter supplies a previously recorded identity.
    func reopen(_ id: UUID, matches: (Data) throws -> Bool) throws -> ImportedPDF {
        let folder = directory.appendingPathComponent(id.uuidString)
        let file = folder.appendingPathComponent("source.pdf")
        let manifest = folder.appendingPathComponent("pages.json")
        let bytes = try read(file)
        guard try matches(bytes) else { throw TransferError.changed }
        let sheets = try inspectImport(file)
        let handle = try FileHandle(forReadingFrom: manifest)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: Self.maxManifestBytes + 1),
              data.count <= Self.maxManifestBytes else {
            throw TransferError.changed
        }
        let pages = try JSONDecoder().decode([ImportedPDF.Page].self, from: data)
        guard pages.map(\.index) == Array(sheets.indices), pages.map(\.sheet) == sheets,
              Set(pages.map(\.id)).count == sheets.count else { throw TransferError.changed }
        return ImportedPDF(file: file, pages: pages, snapshot: bytes)
    }

    func copyIn(_ original: URL) throws -> ImportedPDF {
        let bytes = try read(original)
        var pages = [ImportedPDF.Page]()
        let folder = try publish { scratch in
            let file = scratch.appendingPathComponent("source.pdf")
            try bytes.write(to: file, options: .withoutOverwriting)
            try checkpoint()
            for (index, sheet) in try inspectImport(file).enumerated() {
                pages.append(.init(id: UUID(), index: index, sheet: sheet))
            }
            try JSONEncoder().encode(pages).write(to: scratch.appendingPathComponent("pages.json"),
                                                  options: .withoutOverwriting)
            guard try read(file) == bytes else { throw TransferError.changed }
        }
        return ImportedPDF(file: folder.appendingPathComponent("source.pdf"), pages: pages, snapshot: bytes)
    }

    static func validate(_ lines: [InkLine], in frame: PDFSheet) throws {
        guard lines.count <= 1000 else { throw TransferError.limit }
        for line in lines {
            guard [line.x1, line.x2].allSatisfy({ (0...frame.width).contains($0) }),
                  [line.y1, line.y2].allSatisfy({ (0...frame.height).contains($0) }) else {
                throw TransferError.invalidInk
            }
        }
    }

    func export(_ document: ImportedPDF, order: [UUID], selected: [UUID],
                ink: [UUID: [InkLine]]) throws -> URL {
        try checkpoint()
        // A unique subset of the validated import cannot exceed its area.
        let ids = Set(document.pages.map(\.id))
        let picked = Set(selected)
        guard !picked.isEmpty, picked.count == selected.count, picked.isSubset(of: ids),
              order.count == ids.count, Set(order) == ids, Set(ink.keys).isSubset(of: ids) else {
            throw TransferError.invalidSelection
        }
        let plan = try order.filter(picked.contains).map { id -> OutputSheet in
            guard let page = document.pages.first(where: { $0.id == id }) else {
                throw TransferError.invalidSelection
            }
            let frame = page.sheet.displayed
            let lines = ink[id] ?? []
            try Self.validate(lines, in: frame)
            return OutputSheet(index: page.index, frame: frame, lines: lines)
        }
        let folder = try publish { scratch in
            guard try read(document.file) == document.snapshot else { throw TransferError.changed }
            let file = scratch.appendingPathComponent("export.pdf")
            try checkpoint()
            try codec.render(document.file, pages: plan, to: file)
            _ = try read(file)
            try checkpoint()
            guard try codec.inspect(file) == plan.map(\.frame) else { throw TransferError.verification }
        }
        return folder.appendingPathComponent("export.pdf")
    }
}
