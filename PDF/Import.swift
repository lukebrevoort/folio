import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Keep this receipt with the eventual Library entry. No provider URL is retained.
struct PDFReceipt: Codable, Equatable, Sendable {
    let package: UUID
    let manifestSHA256: Data
}

struct PDFNotebook: Sendable {
    struct Page: Codable, Equatable, Sendable {
        let id: UUID
        let sourceIndex: Int  // Zero based, independent of later selection.
        let geometry: PDFGeometry
    }

    let package: UUID
    let writer: InkNotebook
    let source: Data
    let pages: [Page]

    // Underlay bindings use the writable book identity. Storage lookup
    // always uses the immutable asset, shared by any duplicated overlays.
    var mixedAsset: UUID? = nil
    var asset: UUID { mixedAsset ?? package }

    func background(for id: UUID) -> Page? { pages.first { $0.id == id } }
}

/// Inspect the captured bytes, never a second read of the provider path.
struct PDFReader: Sendable {
    let inspect: @Sendable (Data) throws -> [PDFGeometry]
    let sha256: @Sendable (Data) throws -> Data
}

/// One private app-owned root, separate from the current writer's directory.
/// Only receipt-addressed directories are published. A hidden stage is never opened as a book.
actor PDFImports {
    private struct Manifest: Codable {
        let version: Int
        let package: UUID
        let sourceSHA256: Data
        let pages: [PDFNotebook.Page]
    }

    static let maxPages = 100
    static let maxBytes = 16 * 1024 * 1024
    private static let maxManifest = 64 * 1024
    private let root: URL
    private let reader: PDFReader
    private let writeStagedIndex: (@Sendable (Data, URL) throws -> Void)?

    init(root: URL, reader: PDFReader,
         writeStagedIndex: (@Sendable (Data, URL) throws -> Void)? = nil) {
        self.root = root
        self.reader = reader
        self.writeStagedIndex = writeStagedIndex
    }

    /// The picker owner coordinates access to the selected local file for the duration of this call.
    func publish(from selected: URL) async throws -> PDFReceipt {
        guard root.isFileURL, (root.host ?? "").isEmpty else { throw PDFImportError.unavailable }
        let bytes = try read(selected, limit: Self.maxBytes)
        let sheets = try layouts(bytes)
        let package = UUID()
        let stage = root.appendingPathComponent(".pending-" + package.uuidString, isDirectory: true)
        let destination = root.appendingPathComponent(package.uuidString, isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var published = false
        defer { if !published { try? files.removeItem(at: stage) } }

        try bytes.write(to: stage.appendingPathComponent("source.pdf"), options: .withoutOverwriting)
        let pages = try await blanks(in: stage, sheets: sheets)
        let manifest = Manifest(version: 1, package: package, sourceSHA256: try reader.sha256(bytes), pages: pages)
        let data = try PropertyListEncoder().encode(manifest)
        guard data.count <= Self.maxManifest else { throw PDFImportError.limit }
        try data.write(to: stage.appendingPathComponent("source.plist"), options: .withoutOverwriting)
        let receipt = PDFReceipt(package: package, manifestSHA256: try reader.sha256(data))

        // Close the staged writer and read back through the same path as a cold open.
        try await verifyBlanks(receipt, in: stage)
        try Task.checkCancellation()
        try files.moveItem(at: stage, to: destination)
        published = true
        return receipt
    }

    func reopen(_ receipt: PDFReceipt) async throws -> PDFNotebook {
        try await load(receipt, in: root.appendingPathComponent(receipt.package.uuidString, isDirectory: true))
    }

    private func blanks(in directory: URL, sheets: [PDFGeometry]) async throws -> [PDFNotebook.Page] {
        let writer: InkNotebook
        if let writeStagedIndex {
            writer = try await InkNotebook(directory: directory, writeIndex: writeStagedIndex)
        } else {
            writer = try await InkNotebook(directory: directory)
        }
        var pages: [PDFNotebook.Page] = []
        for (index, geometry) in sheets.enumerated() {
            try Task.checkCancellation()
            try await writer.create(blank: Data())
            guard let id = await writer.active else { throw PDFImportError.mismatch }
            pages.append(.init(id: id, sourceIndex: index, geometry: geometry))
        }
        try await writer.select(pages[0].id)
        return pages
    }

    private func verifyBlanks(_ receipt: PDFReceipt, in stage: URL) async throws {
        let book = try await load(receipt, in: stage)
        guard await book.writer.active == book.pages.first?.id else { throw PDFImportError.mismatch }
        for page in book.pages {
            try Task.checkCancellation()
            let saved = try await book.writer.pages.open(page.id)
            guard saved.revision == 0, !saved.pending, saved.archive.isEmpty else { throw PDFImportError.mismatch }
        }
    }

    // A mixed asset has no separate ink writer. Capture once before making
    // reservations, then publish only the two immutable, verified files.
    struct Asset: Sendable {
        let receipt: PDFReceipt
        let pages: [PDFNotebook.Page]
        let source: Data
        fileprivate let manifest: Data
    }

    func capture(_ selected: URL) throws -> Asset {
        let bytes = try read(selected, limit: Self.maxBytes)
        let pages = try layouts(bytes).enumerated().map {
            PDFNotebook.Page(id: UUID(), sourceIndex: $0.offset, geometry: $0.element)
        }
        let manifest = Manifest(version: 1, package: UUID(), sourceSHA256: try reader.sha256(bytes), pages: pages)
        let data = try PropertyListEncoder().encode(manifest)
        guard data.count <= Self.maxManifest else { throw PDFImportError.limit }
        let receipt = PDFReceipt(package: manifest.package, manifestSHA256: try reader.sha256(data))
        return Asset(receipt: receipt, pages: pages, source: bytes, manifest: data)
    }

    func publish(_ asset: Asset) throws {
        let id = asset.receipt.package.uuidString
        let stage = root.appendingPathComponent(".pending-" + id, isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        // Only this call's successful exclusive directory creation grants
        // cleanup authority. Never remove the published asset or a prior stage.
        var published = false
        defer { if !published { try? files.removeItem(at: stage) } }
        try asset.source.write(to: stage.appendingPathComponent("source.pdf"), options: .withoutOverwriting)
        try asset.manifest.write(to: stage.appendingPathComponent("source.plist"), options: .withoutOverwriting)
        try Task.checkCancellation()
        try files.moveItem(at: stage, to: root.appendingPathComponent(id, isDirectory: true))
        published = true
    }

    func asset(_ receipt: PDFReceipt) throws -> Asset {
        try verified(receipt, in: root.appendingPathComponent(receipt.package.uuidString, isDirectory: true))
    }

    private func verified(_ receipt: PDFReceipt, in directory: URL) throws -> Asset {
        let data = try read(directory.appendingPathComponent("source.plist"), limit: Self.maxManifest, owned: true)
        guard try reader.sha256(data) == receipt.manifestSHA256 else { throw PDFImportError.mismatch }
        let manifest = try PropertyListDecoder().decode(Manifest.self, from: data)
        guard manifest.version == 1, manifest.package == receipt.package else { throw PDFImportError.mismatch }
        let bytes = try read(directory.appendingPathComponent("source.pdf"), limit: Self.maxBytes, owned: true)
        guard try reader.sha256(bytes) == manifest.sourceSHA256 else { throw PDFImportError.mismatch }
        let sheets = try layouts(bytes)
        let pages = manifest.pages
        let order = pages.map(\.id)
        guard sheets == pages.map(\.geometry), pages.map(\.sourceIndex) == Array(sheets.indices),
              Set(order).count == sheets.count else { throw PDFImportError.mismatch }

        return Asset(receipt: receipt, pages: pages, source: bytes, manifest: data)
    }

    private func load(_ receipt: PDFReceipt, in directory: URL) async throws -> PDFNotebook {
        let asset = try verified(receipt, in: directory)
        let pages = asset.pages, bytes = asset.source, order = pages.map(\.id)
        // Never call resume(blank:) here. A missing notebook must not silently acquire a new page.
        let files = FileManager.default
        guard files.fileExists(atPath: directory.appendingPathComponent("folio-notebook.plist").path),
              files.fileExists(atPath: directory.appendingPathComponent("folio-pages/.writer").path)
        else { throw PDFImportError.unavailable }
        let writer = try await InkNotebook(directory: directory)
        let ids = try await writer.pages.list()
        guard ids.count == order.count, Set(ids) == Set(order),
              let active = await writer.active, order.contains(active),
              await Self.matches(writer, order: order) else { throw PDFImportError.mismatch }
        _ = try await writer.pages.open(active)
        try Task.checkCancellation()
        return PDFNotebook(package: receipt.package, writer: writer, source: bytes, pages: pages)
    }

    @MainActor private static func matches(_ writer: InkNotebook, order: [UUID]) -> Bool {
        let rows = writer.state(saving: false)["pages"] as? [[String: String]]
        return rows?.map { $0["id"] } == order.map { $0.uuidString }
    }

    private func layouts(_ bytes: Data) throws -> [PDFGeometry] {
        try Task.checkCancellation()
        let pages = try reader.inspect(bytes)
        guard (1...Self.maxPages).contains(pages.count) else { throw PDFImportError.limit }
        var budget = 64 * 1024 * 1024
        for page in pages {
            budget -= Int(ceil(page.paperSize.width)) * Int(ceil(page.paperSize.height))
            guard budget >= 0 else { throw PDFImportError.limit }
        }
        return pages
    }

    private func read(_ url: URL, limit: Int, owned: Bool = false) throws -> Data {
        try Task.checkCancellation()
        guard url.isFileURL, (url.host ?? "").isEmpty, !url.path.utf8.contains(0) else {
            throw PDFImportError.unavailable
        }
        let descriptor = url.withUnsafeFileSystemRepresentation { path in
            path.map { open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK) } ?? -1
        }
        guard descriptor >= 0 else { throw PDFImportError.unavailable }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              !owned || info.st_nlink == 1 else { throw PDFImportError.unavailable }
        guard info.st_size > 0, info.st_size <= limit else { throw PDFImportError.limit }
        let expected = Int(info.st_size)
        var bytes = Data()
        while bytes.count <= expected {
            try Task.checkCancellation()
            let count = min(64 * 1024, expected - bytes.count + 1)
            guard let next = try handle.read(upToCount: count), !next.isEmpty else { break }
            bytes.append(next)
        }
        guard bytes.count == expected else { throw PDFImportError.mismatch }
        return bytes
    }
}
