import Foundation

/// Construct once per settled Pages presentation. Retire on book, visit or paper changes.
@MainActor
final class ThumbnailBook {
    let id: UUID
    let writer: InkNotebook
    let session: UUID
    private let paper: CGSize
    private let pdf: PDFNotebook?
    private var mixed: [UUID: PDFNotebook] = [:]

    init(ordinary: OriginalPageTurns, paper: CGSize) throws {
        guard try WriterNavigation.originalID(ordinary.writer) == ordinary.originalID else {
            throw PDFImportError.mismatch
        }
        id = ordinary.originalID
        writer = ordinary.writer
        session = ordinary.writer.paperSession
        self.paper = paper
        pdf = nil
    }

    // Library-created books use a registered UUID, independent of the first
    // page. Require the committed visit and its matching directory together.
    init?(registered: OriginalPageTurns, source: NotebookRoutes.Page, paper: CGSize, mixed: [UUID: PDFNotebook] = [:]) {
        self.mixed = mixed
        guard registered.savedPage == source, registered.originalID == source.book,
              registered.writer.paperDirectory.lastPathComponent == source.book.uuidString else { return nil }
        id = source.book
        writer = registered.writer
        session = source.session
        self.paper = paper
        pdf = nil
    }

    // Only the receipt-validated, already-open import. Never reopen or bind a canvas.
    init(imported: PDFNotebook) {
        id = imported.package
        writer = imported.writer
        session = imported.writer.paperSession
        paper = .zero
        pdf = imported
    }

    func request(_ page: UUID) -> ThumbnailRequest? {
        guard writer.paperSession == session, writer.contains(page),
              !writer.pages.pendingPageIDs.contains(page) else { return nil }
        let document = pdf ?? mixed[page]
        let sheet = document?.background(for: page)
        if let document, document.writer !== writer || document.package != id || sheet == nil { return nil }
        if let pdf {
            guard let sheet, pdf.pages.indices.contains(sheet.sourceIndex),
                  pdf.pages[sheet.sourceIndex] == sheet else { return nil }
        }
        return ThumbnailRequest(book: id, page: page, root: writer.paperDirectory,
                                paper: sheet?.geometry.paperSize ?? paper,
                                sheet: sheet, source: document?.source)
    }
}

struct ThumbnailRequest: Sendable {
    let book, page: UUID
    let root: URL
    let paper: CGSize
    let sheet: PDFNotebook.Page?
    let source: Data?

    fileprivate func committed() throws -> StoredPage {
        let url = root.appendingPathComponent("folio-pages").appendingPathComponent(page.uuidString + ".folio-page")
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? Int, (1...16_777_216).contains(size) else { throw PDFImportError.limit }
        let bytes = try Data(contentsOf: url)
        let fields = try PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any]
        guard bytes.count == size, fields?["format"] as? Int == 1 else { throw PDFImportError.unsupported }
        let record = try PropertyListDecoder().decode(StoredPage.self, from: bytes)
        guard record.id == page else { throw PDFImportError.mismatch }
        return record
    }

    func fit(ink: CGRect) throws -> (frame: CGRect, scale: CGFloat) {
        let base = CGRect(origin: .zero, size: paper)
        let page = sheet == nil && !ink.isNull ? base.union(ink) : base
        guard paper.width >= 1, paper.height >= 1,
              [page.minX,page.minY,page.maxX,page.maxY].allSatisfy({ $0.isFinite && abs($0) <= 65536 })
        else { throw PDFImportError.limit }
        return (page, min(159 / page.width, 199 / page.height))
    }
}

private actor ThumbnailQueue {
    static let shared = ThumbnailQueue()
    func render<T: Sendable>(_ request: ThumbnailRequest,
                             draw: @Sendable (ThumbnailRequest, Data) throws -> T) throws -> (StoredPage,T) {
        try Task.checkCancellation()
        let record = try request.committed()
        try Task.checkCancellation()
        let image = try draw(request, record.ink)
        try Task.checkCancellation()
        let latest = try request.committed()
        guard record.revision == latest.revision, record.ink == latest.ink else { throw PDFImportError.mismatch }
        return (record,image)
    }
}

/// One per visible tile. The owner supplies its current presentation at delivery time.
@MainActor
final class ThumbnailSlot {
    private var task: Task<Void,Never>?
    private var token = UUID()
    deinit { task?.cancel() }

    func cancel() {
        task?.cancel()
        task = nil
        token = UUID()
    }

    @discardableResult
    func show<T: Sendable>(_ page: UUID, current: @escaping @MainActor () -> ThumbnailBook?,
                           draw: @escaping @Sendable (ThumbnailRequest,Data) throws -> T,
                           display: @escaping @MainActor (T?) -> Void) -> Task<Void,Never>? {
        cancel()
        display(nil)
        guard let book = current(), let request = book.request(page) else { return nil }
        let stamp = token
        let job = Task { [weak self, weak book] in
            guard let (record,image) = try? await ThumbnailQueue.shared.render(request, draw: draw),
                  !Task.isCancelled, self?.token == stamp, let book, current() === book,
                  book.request(page) != nil else { return }
            if let cached = book.writer.pages.snapshot(for: page) {
                guard !cached.pending, cached.revision == record.revision, cached.archive == record.ink else { return }
            }
            display(image)
        }
        task = job
        return job
    }
}
