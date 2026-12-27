import Foundation

/// The ordinary notebook keeps its original location, format and writer lock.
/// A registered PDF has its own fixed page set. Only the active writer owns
/// its current position. Inactive covers remember the last confirmed UUID.
@MainActor
final class PDFLibrary<Background>: FilingCatalog {
    private struct Entry: Codable {
        let receipt: PDFReceipt
        let title: String
        let order: [UUID]
        var parked: UUID?
        var id: UUID { receipt.package }
    }

    private struct Index: Codable {
        let version: Int
        let ordinary: UUID
        var recent: UUID
        var documents: [Entry]
    }

    private struct Document {
        let book: PDFNotebook
        let background: Background
        let turns: PDFPageTurns
    }

    let ordinary: OriginalPageTurns
    private let directory, indexURL: URL
    private let imports: PDFImports
    private let decode: @MainActor (Data) throws -> Void
    private let prepare: @MainActor (PDFNotebook) throws -> Background
    private var index: Index
    private var document: Document?
    private static var indexLimit: Int { 2 * 1024 * 1024 }

    var needsLibrary: Bool { document == nil && index.recent != ordinary.originalID }
    var fixedPages: Bool { document != nil }
    var background: Background? { document?.background }
    // The immutable import and existing writer, only while this document is active.
    var openedPDF: PDFNotebook? { document?.book }
    var current: OriginalPageTurns {
        guard let book = document?.book else { return ordinary }
        return OriginalPageTurns(originalID: book.package, writer: book.writer)
    }

    init(root: URL, blank: Data, reader: PDFReader,
         decode: @escaping @MainActor (Data) throws -> Void,
         prepare: @escaping @MainActor (PDFNotebook) throws -> Background) async throws {
        directory = root.appendingPathComponent("folio-pdfs", isDirectory: true)
        indexURL = directory.appendingPathComponent("library.plist")
        imports = PDFImports(root: directory, reader: reader)
        self.decode = decode
        self.prepare = prepare

        // Take the ordinary writer lock before reading the Library. A second
        // app instance must not register from a stale copy of this index.
        let writer = try InkNotebook(directory: root)
        let stored: Index?
        do {
            let bytes = try Data(contentsOf: indexURL)
            guard bytes.count <= Self.indexLimit else { throw PDFImportError.limit }
            stored = try PropertyListDecoder().decode(Index.self, from: bytes)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            stored = nil
        }
        if stored == nil {
            try await writer.resume(blank: blank)
        }
        guard let active = writer.active, writer.contains(active) else { throw PDFImportError.mismatch }
        let original = try WriterNavigation.originalID(writer)
        let record = try await writer.pages.open(active)
        try decode(record.archive)
        ordinary = OriginalPageTurns(originalID: original, writer: writer)
        index = stored ?? Index(version: 1, ordinary: original, recent: original, documents: [])
        guard index.version == 1, index.ordinary == original, !record.pending,
              index.documents.allSatisfy({ entry in
                  entry.receipt.manifestSHA256.count == 32 && !entry.title.isEmpty &&
                      (1...PDFImports.maxPages).contains(entry.order.count) &&
                      Set(entry.order).count == entry.order.count &&
                      (entry.id != index.recent || entry.parked == nil)
              }) else { throw PDFImportError.mismatch }
        if index.recent != original {
            guard let entry = index.documents.first(where: { $0.id == index.recent }) else {
                throw PDFImportError.mismatch
            }
            // Never paint a substitute page if the last package is unavailable.
            // Offer the other notebooks explicitly, without changing Continue.
            do { document = try await load(entry) }
            catch { try Task.checkCancellation() }
        }
        // A previously unavailable document has no confirmed parked page.
        // Restore its UUID only from a newly verified package on cold open.
        for i in index.documents.indices where index.documents[i].id != index.recent &&
            index.documents[i].parked == nil {
            let recovered = try? await load(index.documents[i])
            try Task.checkCancellation()
            index.documents[i].parked = recovered?.book.writer.active
        }
        guard valid(index, document) else { throw PDFImportError.mismatch }
    }

    private func load(_ entry: Entry) async throws -> Document {
        let book = try await imports.reopen(entry.receipt)
        guard book.pages.map(\.id) == entry.order else { throw PDFImportError.mismatch }
        return try prepared(book)
    }

    private func prepared(_ book: PDFNotebook) throws -> Document {
        guard let id = book.writer.active, let snapshot = book.writer.pages.snapshot(for: id),
              !snapshot.pending, book.background(for: id) != nil else { throw PDFImportError.mismatch }
        try decode(snapshot.archive)
        return Document(book: book, background: try prepare(book),
                        turns: PDFPageTurns(book, settled: { true }, decode: decode))
    }

    func shelf(visit: UUID) -> SavedShelf {
        project(index, document, visit)
    }

    private func project(_ index: Index, _ live: Document?, _ visit: UUID) -> SavedShelf {
        var items = [SavedShelf.Item]()
        var positions = [SavedShelf.Position]()
        if let page = ordinary.savedPage {
            items.append(.init(id: page.book, parentID: nil, title: "My notebook",
                               kind: .notebook, pageIDs: page.order))
            positions.append(.init(notebookID: page.book, pageID: page.pageID, reachable: true))
        }
        for entry in index.documents {
            items.append(.init(id: entry.id, parentID: nil, title: entry.title,
                               kind: .notebook, pageIDs: entry.order))
            if let id = entry.id == live?.book.package ? live?.book.writer.active : entry.parked {
                positions.append(.init(notebookID: entry.id, pageID: id, reachable: true))
            }
        }
        let recent = live != nil || index.recent == ordinary.originalID ? index.recent : nil
        return SavedShelf(visit: visit, items: items, positions: positions, recent: recent)
    }

    private func valid(_ next: Index, _ live: Document?) -> Bool {
        let shelf = project(next, live, UUID())
        return shelf.isValid && shelf.positions.contains { $0.notebookID == ordinary.originalID } &&
            (live == nil || next.recent == live?.book.package)
    }

    private func commit(_ next: Index, _ live: Document?, admitted: @MainActor () -> Bool) throws {
        var next = next
        if let prior = document?.book,
           let i = next.documents.firstIndex(where: { $0.id == prior.package }) {
            next.documents[i].parked = prior.writer.active
        }
        guard valid(next, live) else { throw PDFImportError.mismatch }
        let bytes = try PropertyListEncoder().encode(next)
        guard bytes.count <= Self.indexLimit else { throw PDFImportError.limit }
        guard admitted(), !Task.isCancelled, current.savedPage != nil else { throw PDFImportError.unavailable }
        // No suspension, fallible work or second commit after publishing Continue.
        try bytes.write(to: indexURL, options: .atomic)
        index = next
        document = live
        current.writer.renewPaperSession()
    }

    func open(book: UUID, page: UUID, admitted: @MainActor () -> Bool) async throws {
        guard book != index.recent, admitted(),
              shelf(visit: UUID()).allows(folder: nil, book: book, page: page) else {
            throw PDFImportError.unavailable
        }
        var next = index
        next.recent = book
        let live: Document?
        if book == ordinary.originalID {
            guard ordinary.savedPage?.pageID == page,
                  let saved = ordinary.writer.pages.snapshot(for: page) else { throw PDFImportError.mismatch }
            try decode(saved.archive)
            live = nil
        } else {
            guard let i = next.documents.firstIndex(where: { $0.id == book }) else {
                throw PDFImportError.mismatch
            }
            let opened = try await load(next.documents[i])
            guard opened.book.writer.active == page else { throw PDFImportError.mismatch }
            next.documents[i].parked = nil
            live = opened
        }
        try commit(next, live, admitted: admitted)
    }

    func addPDF(from file: URL, admitted: @MainActor () -> Bool) async throws {
        guard admitted(), current.savedPage != nil else { throw PDFImportError.unavailable }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let receipt = try await imports.publish(from: file)
        do {
            try await register(receipt, file: file, admitted: admitted)
        } catch {
            // Only undo this call's fresh package. If visibility of an
            // interrupted index write is uncertain, preserve its bytes.
            if definitelyUnlisted(receipt) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(receipt.package.uuidString))
            }
            throw error
        }
    }

    private func definitelyUnlisted(_ receipt: PDFReceipt) -> Bool {
        guard !index.documents.contains(where: { $0.id == receipt.package }) else { return false }
        do {
            let disk = try PropertyListDecoder().decode(Index.self, from: Data(contentsOf: indexURL))
            return disk.version == index.version && disk.ordinary == index.ordinary &&
                !disk.documents.contains(where: { $0.id == receipt.package })
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return index.documents.isEmpty
        } catch { return false }
    }

    private func register(_ receipt: PDFReceipt, file: URL, admitted: @MainActor () -> Bool) async throws {
        // Never enumerate package directories to discover books. An interruption
        // before the index commit must not create a cover or move Continue.
        let book = try await imports.reopen(receipt)
        guard book.writer.active == book.pages.first?.id else { throw PDFImportError.mismatch }
        let live = try prepared(book)
        let name = file.deletingPathExtension().lastPathComponent
            .components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespaces)
        let stem = name.isEmpty ? "Imported PDF" : String(name.prefix(100))
        var title = stem
        let existing = Set(index.documents.map(\.title) + ["My notebook"])
        var number = 2
        while existing.contains(title) {
            title = "\(stem) (\(number))"
            number += 1
        }
        var next = index
        next.documents.append(Entry(receipt: receipt, title: title, order: book.pages.map(\.id)))
        next.recent = receipt.package
        try commit(next, live, admitted: admitted)
    }

    func turn(_ request: NotebookRoutes.Request, admitted: @MainActor () -> Bool)
        async throws -> NotebookRoutes.Acknowledgment {
        guard let document else { return .refused }
        return try await document.turns.apply(request, admitted: admitted)
    }
}
