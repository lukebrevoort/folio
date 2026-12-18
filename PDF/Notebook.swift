import Foundation
import FolioLibrary
import FolioStorage
import NotebookPages

// One isolated catalog per imported PDF. Run serially under a trusted scratch
// root. These synthetic JSON archives must never be opened as PencilKit ink.
struct PDFNotebook {
    let directory: URL
    let codec: any PDFCodec
    let sha256: (Data) throws -> Data

    private struct Attachment: Codable {
        let notebook: UUID
        let page: UUID
        let copy: UUID
        let digest: Data
        let source: UUID
        let index: Int
        let lines: [InkLine]
    }

    struct Opened {
        let document: ImportedPDF
        let order: [UUID]
        let ink: [UUID: [InkLine]]
    }

    // The final directory name is the catalog's notebook ID. A partial
    // import is never published, even if some individual pages committed.
    func importCopy(_ source: URL, markup: [Int: [InkLine]]) async throws -> UUID {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let scratch = directory.appendingPathComponent(".pending-" + UUID().uuidString)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        let document = try PDFTransfer(directory: scratch, codec: codec).copyIn(source)
        guard let copy = UUID(uuidString: document.file.deletingLastPathComponent().lastPathComponent),
              markup.keys.allSatisfy(document.pages.indices.contains) else {
            throw TransferError.invalidSelection
        }
        let digest = try document.fingerprint(using: sha256)
        guard digest.count == 32 else { throw TransferError.verification }
        let catalog = try NotebookPages(appData: scratch)
        let book = try await catalog.apply(.create(.notebook, title: "PDF", parentID: nil)).itemID
        for page in document.pages {
            try Task.checkCancellation()
            let lines = markup[page.index] ?? []
            try PDFTransfer.validate(lines, in: page.sheet.displayed)
            let ticket = try await catalog.reserve(in: book)
            let attachment = Attachment(notebook: book, page: ticket.pageID, copy: copy, digest: digest,
                                        source: page.id, index: page.index, lines: lines)
            let archive = try JSONEncoder().encode(attachment)
            _ = try await catalog.finish(ticket, initialArchive: archive)
        }
        try Task.checkCancellation()
        try fm.moveItem(at: scratch, to: directory.appendingPathComponent(book.uuidString))
        return book
    }

    // Reject missing files before the store initializers can create a fresh
    // empty catalog. Like NotebookPages, assume no concurrent path replacement.
    private func require(_ url: URL, _ type: FileAttributeType, max: Int = 262144) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == type,
              type == .typeDirectory || ((attrs[.size] as? NSNumber)?.intValue ?? Int.max) <= max
        else { throw TransferError.changed }
    }

    func reopen(_ book: UUID) async throws -> Opened {
        try Task.checkCancellation()
        let root = directory.appendingPathComponent(book.uuidString)
        let library = root.appendingPathComponent("folio-library")
        let pages = library.appendingPathComponent(book.uuidString)
        for folder in [root, library, pages] { try require(folder, .typeDirectory) }
        for file in ["folio-library.plist", ".folio-library.lock"] {
            try require(library.appendingPathComponent(file), .typeRegular)
        }
        try require(pages.appendingPathComponent(".writer"), .typeRegular)
        let catalog = try NotebookPages(appData: root)
        let snapshot = await catalog.snapshot()
        guard snapshot.items.count == 1, let item = snapshot.items.first,
              item.id == book, item.kind == .notebook,
              (1...PDFTransfer.maxPages).contains(item.pageIDs.count) else { throw TransferError.changed }
        let store = try PageStore(directory: pages)
        var attachments = [Attachment]()
        for id in item.pageIDs {
            try Task.checkCancellation()
            try require(pages.appendingPathComponent(id.uuidString + ".folio-page"), .typeRegular)
            let data = try await store.load(id).ink
            let attachment = try JSONDecoder().decode(Attachment.self, from: data)
            guard attachment.page == id, attachment.notebook == book else { throw TransferError.changed }
            attachments.append(attachment)
        }
        guard let first = attachments.first, first.digest.count == 32 else { throw TransferError.changed }
        let folder = root.appendingPathComponent(first.copy.uuidString)
        try require(folder, .typeDirectory)
        try require(folder.appendingPathComponent("source.pdf"), .typeRegular, max: PDFTransfer.maxBytes)
        try require(folder.appendingPathComponent("pages.json"), .typeRegular, max: PDFTransfer.maxManifestBytes)
        let document = try PDFTransfer(directory: root, codec: codec).reopen(first.copy) {
            try sha256($0) == first.digest
        }
        guard document.pages.count == attachments.count else { throw TransferError.changed }
        var ink = [UUID: [InkLine]]()
        for attachment in attachments {
            guard attachment.copy == first.copy, attachment.digest == first.digest,
                  document.pages.indices.contains(attachment.index),
                  document.pages[attachment.index].id == attachment.source,
                  ink[attachment.source] == nil else { throw TransferError.changed }
            try PDFTransfer.validate(attachment.lines, in: document.pages[attachment.index].sheet.displayed)
            ink[attachment.source] = attachment.lines
        }
        return Opened(document: document, order: attachments.map(\.source), ink: ink)
    }

    func exportCopy(_ book: UUID) async throws -> URL {
        let opened = try await reopen(book)
        return try PDFTransfer(directory: directory, codec: codec).export(
            opened.document, order: opened.order, selected: opened.order, ink: opened.ink)
    }
}
