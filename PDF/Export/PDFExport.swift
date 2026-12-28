import Foundation

/// One coordinator per writer module. Only admission consults the live visit.
/// Once admitted, the job owns its source and ordered copy-on-write ink bytes.
@MainActor
final class PDFExport {
    @MainActor final class Request {
        let package, page, visit: UUID
        let revision: UInt64
        /// nil preserves whole-book export. Explicit IDs must follow notebook order.
        let pageIDs: [UUID]?
        fileprivate let expectedOrder: [UUID]?
        fileprivate var used = false

        init(package: UUID, page: UUID, visit: UUID, revision: UInt64, pageIDs: [UUID]? = nil) {
            self.package = package
            self.page = page
            self.visit = visit
            self.revision = revision
            self.pageIDs = pageIDs
            expectedOrder = nil
        }

        /// Decode against the issued grant. The module still owns ticket
        /// consumption and rechecks writer, canvas and input at admission.
        init?(packet: [String: Any], ticket: String, owner: NotebookRoutes.Page) {
            guard let fields = packet as? [String: String],
                  fields.count == (fields["pageIDs"] == nil ? 8 : 9),
                  fields["ticket"] == ticket, UUID(uuidString: ticket) != nil,
                  let command = WriterCommand(packet), command.op == "exportPDF",
                  command.book == owner.book, command.visit == owner.session,
                  command.page == owner.pageID, command.revision == owner.revision,
                  owner.valid, owner.order.count <= PDFImports.maxPages else { return nil }
            if let raw = fields["pageIDs"] {
                guard !raw.isEmpty, raw.utf8.count <= owner.order.count * 37 - 1 else { return nil }
                let tokens = raw.split(separator: ",", omittingEmptySubsequences: false)
                var ids = [UUID]()
                for token in tokens {
                    guard token.utf8.count == 36, let id = UUID(uuidString: String(token)) else { return nil }
                    ids.append(id)
                }
                let membership = Set(ids)
                guard owner.order.filter(membership.contains) == ids else { return nil }
                pageIDs = ids
            } else {
                pageIDs = nil
            }
            package = owner.book
            page = owner.pageID
            visit = owner.session
            revision = owner.revision
            expectedOrder = owner.order
        }
    }

    struct Sheet: Sendable {
        let id: UUID
        let sourceIndex: Int
        /// Writable sheets have no PDF source. The origin includes negative ink extents.
        let paper: PaperStyle?
        let origin: CGPoint
        let revision: UInt64
        let ink: Data
        let size: CGSize
        /// Original lower-left PDF coordinates to normalized lower-left paper.
        /// Neither canvas zoom nor a screen origin participates in this map.
        let sourceTransform: [CGFloat]

        fileprivate init(_ saved: StoredPage, paper: PaperStyle, frame: CGRect) {
            id = saved.id
            revision = saved.revision
            ink = saved.ink
            sourceIndex = -1
            sourceTransform = []
            size = frame.size
            origin = frame.origin
            self.paper = paper
        }

        fileprivate init(_ page: PDFNotebook.Page, _ saved: InkPages.Snapshot) {
            id = page.id
            paper = nil
            origin = .zero
            sourceIndex = page.sourceIndex
            revision = saved.revision
            ink = saved.archive
            let geometry = page.geometry
            size = geometry.paperSize
            let origin = geometry.paperPoint(.zero)
            let x = geometry.paperPoint(CGPoint(x: 1, y: 0))
            let y = geometry.paperPoint(CGPoint(x: 0, y: 1))
            sourceTransform = [x.x - origin.x, origin.y - x.y, y.x - origin.x, origin.y - y.y,
                               origin.x, size.height - origin.y]
        }
    }

    struct Snapshot: Sendable {
        let source: Data
        let sourcePageCount: Int
        let sheets: [Sheet]
    }

    private var active: Request?
    private var presenting = false
    private static let byteLimit = 64 * 1024 * 1024

    /// The Files delegate owns dismissal once presented. A delayed cancellation
    /// or completion for an earlier render cannot consume a newer request.
    func cancel(_ request: Request) {
        request.used = true
        if active === request && !presenting { active = nil }
    }

    private nonisolated static func read(_ file: URL, limit: Int) async throws -> Data {
        try Task.checkCancellation()
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.referenceCount] as? NSNumber)?.intValue == 1,
              let size = attributes[.size] as? NSNumber, size.intValue > 0, size.intValue <= limit
        else { throw PDFImportError.limit }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var bytes = Data()
        while bytes.count <= size.intValue {
            try Task.checkCancellation()
            let length = min(64 * 1024, size.intValue + 1 - bytes.count)
            guard let next = try handle.read(upToCount: length), !next.isEmpty else { break }
            bytes.append(next)
        }
        guard bytes.count == size.intValue else { throw PDFImportError.mismatch }
        return bytes
    }

    private nonisolated static func savedPage(_ file: URL, limit: Int) async throws -> (StoredPage, Int) {
        let bytes = try await read(file, limit: limit)
        return (try PropertyListDecoder().decode(StoredPage.self, from: bytes), bytes.count)
    }

    private func capture(_ request: Request, _ book: PDFNotebook,
                         _ admitted: @MainActor () -> Bool) async throws -> Snapshot {
        let writer = book.writer, ids = book.pages.map(\.id)
        let directory = writer.paperDirectory
        let edits = ids.map { writer.pages.snapshot(for: $0)?.latest }
        func check() throws {
            try Task.checkCancellation()
            try writer.ensureSaved()
            guard active === request, admitted(), request.package == book.package,
                  request.page == writer.active, request.visit == writer.paperSession,
                  request.revision == writer.pages.snapshot(for: request.page)?.revision,
                  ids.map({ writer.pages.snapshot(for: $0)?.latest }) == edits
            else { throw PDFImportError.unavailable }
        }
        try check()
        let order = writer.state(saving: false)["pages"] as? [[String: String]]
        guard request.expectedOrder == nil || request.expectedOrder == ids,
              directory.lastPathComponent == book.package.uuidString,
              (1...PDFImports.maxPages).contains(ids.count), Set(ids).count == ids.count,
              order?.compactMap({ $0["id"] }) == ids.map(\.uuidString),
              book.pages.map(\.sourceIndex) == Array(ids.indices)
        else { throw PDFImportError.mismatch }

        // The active page authenticates the request, not the subset. Never
        // reinterpret a stale, empty or malformed selection as the full book.
        let selected = request.pageIDs ?? ids
        guard !selected.isEmpty, selected.count <= ids.count else { throw PDFImportError.mismatch }
        let membership = Set(selected)
        let pages = book.pages.filter { membership.contains($0.id) }
        guard pages.map(\.id) == selected else { throw PDFImportError.mismatch }

        var budget = Self.byteLimit
        var sheets = [Sheet]()
        for page in pages {
            // An already-mounted page can have a cached snapshot even when its
            // underlying archive is unavailable. Never silently emit a blank.
            let file = directory.appendingPathComponent("folio-pages/\(page.id.uuidString).folio-page")
            let (disk, count) = try await Self.savedPage(file, limit: budget)
            try check()
            let saved = try await writer.pages.open(page.id)
            try check()
            guard disk.id == page.id, !saved.pending, disk.revision == saved.revision,
                  disk.ink == saved.archive else { throw PDFImportError.mismatch }
            budget -= count
            sheets.append(Sheet(page, saved))
        }
        let source = try await Self.read(directory.appendingPathComponent("source.pdf"), limit: PDFImports.maxBytes)
        guard source == book.source else { throw PDFImportError.mismatch }
        try check()
        return Snapshot(source: source, sourcePageCount: ids.count, sheets: sheets)
    }

    func send(_ request: Request, from book: PDFNotebook, reader: PDFReader,
              admitted: @MainActor () -> Bool,
              render: @MainActor (Snapshot, URL) async throws -> Void,
              present: @MainActor (URL) async throws -> Bool) async throws -> Bool {
        try await deliver(request, reader: reader, capture: { try await capture(request, book, admitted) },
                          render: render, present: present)
    }

    // Never infer membership from archive filenames. Deleted sheets can still
    // exist on disk for Restore, and interrupted copies may also be present.
    private struct SavedOrder: Decodable {
        let active, pendingCreation, orderOwner, orderGeneration: UUID?
        let order: [UUID]
        let deleted: InkNotebook.Deleted?
    }

    private func writable(_ request: Request, writer: InkNotebook, owner: NotebookRoutes.Page,
                          size: CGSize, bounds: @MainActor (Data) throws -> CGRect?,
                          admitted: @MainActor () -> Bool) async throws -> Snapshot {
        let ids = request.pageIDs ?? owner.order
        let selected = Set(ids)
        let directory = writer.paperDirectory
        guard owner.valid, request.expectedOrder == owner.order,
              request.package == owner.book, request.page == owner.pageID,
              request.visit == owner.session, request.revision == owner.revision,
              !ids.isEmpty, owner.order.filter(selected.contains) == ids,
              (1...PDFImports.maxPages).contains(owner.order.count),
              (1...4096).contains(size.width), (1...4096).contains(size.height),
              !FileManager.default.fileExists(atPath: directory.appendingPathComponent("source.pdf").path),
              !FileManager.default.fileExists(atPath: directory.appendingPathComponent("source.plist").path)
        else { throw PDFImportError.mismatch }

        let generation = writer.orderGeneration
        let edits = owner.order.map { writer.pages.snapshot(for: $0)?.latest }
        func check() throws {
            try Task.checkCancellation()
            try writer.ensureSaved()
            guard active === request, admitted(), writer.canChangeOrder,
                  writer.orderOwner == nil || writer.orderOwner == owner.book,
                  generation == writer.orderGeneration,
                  OriginalPageTurns(originalID: owner.book, writer: writer).savedPage == owner,
                  owner.order.map({ writer.pages.snapshot(for: $0)?.latest }) == edits
            else { throw PDFImportError.unavailable }
        }
        try check()
        let index = directory.appendingPathComponent("folio-notebook.plist")
        let data = try await Self.read(index, limit: 1024 * 1024)
        try check()
        let disk = try PropertyListDecoder().decode(SavedOrder.self, from: data)
        guard disk.active == owner.pageID, disk.order == owner.order, disk.pendingCreation == nil,
              disk.orderOwner == writer.orderOwner, disk.orderGeneration == generation,
              disk.deleted == writer.deleted else { throw PDFImportError.mismatch }

        var budget = Self.byteLimit
        var frame = CGRect(origin: .zero, size: size)
        var rows = [(StoredPage, PaperStyle)]()
        for id in ids {
            let file = directory.appendingPathComponent("folio-pages/\(id.uuidString).folio-page")
            let (page, count) = try await Self.savedPage(file, limit: budget)
            try check()
            let verified = try await writer.pages.loadSaved(id)
            try check()
            guard page.id == id, page.revision == verified.revision, page.ink == verified.ink
            else { throw PDFImportError.mismatch }
            if let saved = writer.pages.snapshot(for: id) {
                guard !saved.pending, saved.revision == page.revision, saved.archive == page.ink
                else { throw PDFImportError.mismatch }
            }
            budget -= count
            let location = NotebookRoutes.Page(book: owner.book, pageID: id, session: owner.session,
                                               order: owner.order, revision: page.revision)
            rows.append((page, try NotebookPaper.read(location, in: directory)))
            if let ink = try bounds(page.ink) {
                guard !ink.isEmpty, [ink.minX, ink.minY, ink.maxX, ink.maxY].allSatisfy(\.isFinite)
                else { throw PDFImportError.mismatch }
                frame = frame.union(ink.integral)
            }
        }
        // Freeze one size for the copy. Preserve the writer aspect ratio and
        // drawing units even for marks made before a change of orientation.
        let factor = max(frame.width / size.width, frame.height / size.height)
        frame.size = CGSize(width: ceil(size.width * factor), height: ceil(size.height * factor))
        guard frame.width <= 4096, frame.height <= 4096 else { throw PDFImportError.limit }
        guard try await Self.read(index, limit: 1024 * 1024) == data else { throw PDFImportError.mismatch }
        try check()
        return Snapshot(source: Data(), sourcePageCount: 0, sheets: rows.map { Sheet($0.0, paper: $0.1, frame: frame) })
    }

    func send(_ request: Request, from writer: InkNotebook, owner: NotebookRoutes.Page, size: CGSize,
              reader: PDFReader, admitted: @MainActor () -> Bool,
              bounds: @MainActor (Data) throws -> CGRect?,
              render: @MainActor (Snapshot, URL) async throws -> Void,
              present: @MainActor (URL) async throws -> Bool) async throws -> Bool {
        try await deliver(request, reader: reader, capture: {
            try await writable(request, writer: writer, owner: owner, size: size, bounds: bounds, admitted: admitted)
        }, render: render, present: { file in
            guard admitted() else { throw PDFImportError.unavailable }
            return try await present(file)
        })
    }

    /// Stage in a unique private directory, never inside the notebook or at the
    /// user's destination. Present must finish the copy or cancellation before returning.
    private func deliver(_ request: Request, reader: PDFReader,
                         capture: @MainActor () async throws -> Snapshot,
                         render: @MainActor (Snapshot, URL) async throws -> Void,
                         present: @MainActor (URL) async throws -> Bool) async throws -> Bool {
        guard !request.used else { throw PDFImportError.unavailable }
        // A refused delivery must not spring back to life when another job finishes.
        request.used = true
        guard active == nil else { throw PDFImportError.unavailable }
        active = request
        defer { if active === request { active = nil } }
        let copy = try await capture()
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("Folio-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Annotated.pdf")
        try await render(copy, file)
        try Task.checkCancellation()
        guard active === request else { throw CancellationError() }
        let bytes = try await Self.read(file, limit: Self.byteLimit)
        let pages = try reader.inspect(bytes)
        guard pages.count == copy.sheets.count,
              zip(pages, copy.sheets).allSatisfy({ page, sheet in
                  page.clockwise == 0 && abs(page.paperSize.width - sheet.size.width) < 0.01 &&
                      abs(page.paperSize.height - sheet.size.height) < 0.01
              }) else { throw PDFImportError.mismatch }
        try Task.checkCancellation()
        guard active === request else { throw CancellationError() }
        presenting = true
        defer { presenting = false }
        return try await present(file)
    }
}
