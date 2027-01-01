import Foundation

#if PAGE_TRANSACTION_CHECK
@MainActor enum RecoveryCheck {
    static var failCheckpoint = false
}
#endif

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

    private struct Asset: Codable {
        let receipt: PDFReceipt
        let bytes: Int
        var pages: [PDFNotebook.Page]
    }

    // A writable book owns its ink and order, including all inserted overlays.
    // Its catalog order is a checkpoint. Only the live book can append.
    private struct Writable: Codable {
        let id: UUID
        let title: String
        var order: [UUID]
        var parked: UUID?
        var generation: UUID?
        var restoreOrder: [UUID]?
        // Reservation history only. A target may never have reached disk.
        // Never treat these IDs as live membership or permission to delete.
        var abandonedTargets: [UUID]?

        var assets: [Asset]?

        mutating func applyMappings(_ intent: Intent) {
            if let added = intent.insertion {
                assets = (assets ?? []) + [added]
            }
            guard var updated = assets else { return }
            for i in updated.indices {
                for copy in intent.reservations {
                    if let page = updated[i].pages.first(where: { $0.id == copy.source }) {
                        updated[i].pages.append(.init(id: copy.target, sourceIndex: page.sourceIndex,
                                                      geometry: page.geometry))
                    }
                }
            }
            assets = updated
        }

        // An immutable source is charged once, even if overlays are
        // duplicated or retained for Trash. Avoid summing untrusted integers.
        func fitsAssets(adding: Int? = nil) -> Bool {
            var remaining = 64 * 1024 * 1024
            for asset in assets ?? [] {
                guard (1...PDFImports.maxBytes).contains(asset.bytes), asset.bytes <= remaining else { return false }
                remaining -= asset.bytes
            }
            guard let adding else { return true }
            return (1...PDFImports.maxBytes).contains(adding) && adding <= remaining
        }

        var validTargets: Bool {
            guard let targets = abandonedTargets else { return true }
            let reserved = Set(targets)
            return reserved.count == targets.count && reserved.isDisjoint(with: order)
                && reserved.isDisjoint(with: restoreOrder ?? [])
        }
    }

    private struct Index: Codable {
        var version: Int
        let ordinary: UUID
        var recent: UUID
        var documents: [Entry]
        var notebooks: [Writable]?
        var intent: Intent?
        var checkpoint: UUID?
        var digest: Data?

        // Seal the entire mixed checkpoint, including page-to-source mappings.
        // A lost mapping must never turn an inserted page into ordinary paper.
        func checksum(_ reader: PDFReader) throws -> Data {
            var copy = self
            copy.digest = nil
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try reader.sha256(encoder.encode(copy))
        }

        func occupied() -> Set<UUID> {
            var ids: Set<UUID> = [ordinary]
            for entry in documents {
                ids.insert(entry.id)
                ids.formUnion(entry.order)
            }
            for entry in notebooks ?? [] {
                ids.insert(entry.id)
                ids.formUnion(entry.order)
                ids.formUnion(entry.restoreOrder ?? [])
                ids.formUnion(entry.abandonedTargets ?? [])
                ids.formUnion((entry.assets ?? []).map { $0.receipt.package })
            }
            return ids
        }

        mutating func abandon(at i: Int) {
            var targets = intent?.reservations.map(\.target) ?? []
            if let asset = intent?.insertion {
                targets += [asset.receipt.package] + asset.pages.map(\.id)
            }
            if !targets.isEmpty {
                let prior = notebooks?[i].abandonedTargets ?? []
                notebooks?[i].abandonedTargets = prior + targets
            }
            intent = nil
        }
    }

    private struct Copy: Codable {
        let source, target: UUID
    }
    private struct Intent: Codable {
        let book, active, generation: UUID
        let after: [UUID]
        let reservations: [Copy]
        var insertion: Asset?
        var atEnd: Bool?
        var revision: UInt64?
        var blankDigest: Data?

        // Every added ID is either a reserved immediate successor or part of
        // the exact stored inverse. No intent can silently adopt another file.
        func matches(_ record: Writable) -> Bool {
            let before = record.order
            let sourceIDs = Set(before)
            let targetIDs = Set(after)
            guard targetIDs.isDisjoint(with: record.abandonedTargets ?? []), after != before, after.first == before.first, after.contains(active),
                  sourceIDs.contains(active), targetIDs.count == after.count,
                  generation != record.generation else { return false }
            if let asset = insertion {
                guard let atEnd, revision != nil, blankDigest?.count == 32, record.restoreOrder == nil,
                      record.fitsAssets(adding: asset.bytes),
                      reservations.isEmpty, let anchor = before.firstIndex(of: active),
                      !asset.pages.isEmpty, after.count <= PDFImports.maxPages,
                      Set(asset.pages.map(\.id)).isDisjoint(with: sourceIDs) else { return false }
                var expected = before
                expected.insert(contentsOf: asset.pages.map(\.id), at: atEnd ? before.count : anchor + 1)
                return after == expected
            }
            guard atEnd == nil, revision == nil, blankDigest == nil else { return false }
            if let inverse = record.restoreOrder {
                return reservations.isEmpty && inverse == after
            }
            if reservations.isEmpty {
                return targetIDs == sourceIDs || before.filter(targetIDs.contains) == after
            }
            var copies = [UUID: UUID]()
            for copy in reservations {
                guard sourceIDs.contains(copy.source), !sourceIDs.contains(copy.target),
                      copies.updateValue(copy.target, forKey: copy.source) == nil else { return false }
            }
            var expected = [UUID]()
            for id in before {
                expected.append(id)
                if let copy = copies[id] { expected.append(copy) }
            }
            return expected == after
        }
    }

    private struct Document {
        let book: PDFNotebook
        let background: Background
        let turns: PDFPageTurns
    }

    let ordinary: OriginalPageTurns
    private let directory, indexURL: URL
    private let imports: PDFImports
    private let reader: PDFReader
    private var diskIndex: Data?
    private(set) var catalogGeneration: UUID?
    private struct Surface {
        let book: PDFNotebook
        let background: Background
    }
    private var surfaces: [UUID: Surface] = [:]
    var mixedPDFs: [UUID: PDFNotebook] {
        guard let saved = writable?.savedPage else { return [:] }
        let visible = Set(saved.order)
        return surfaces.filter { visible.contains($0.key) }.mapValues(\.book)
    }
    func mixedPDF(for id: UUID) -> PDFNotebook? { surfaces[id]?.book }
    func mixedBackground(for id: UUID) -> Background? { surfaces[id]?.background }
    private let decode: @MainActor (Data) throws -> Void
    private let prepare: @MainActor (PDFNotebook) throws -> Background
    private var index: Index
    private var document: Document?
    private var writable: OriginalPageTurns?
    private let notebookRoot: URL
    private let blankInk: Data
    private var switching = false
    private var recoveryOnly = false
    private static var indexLimit: Int { 2 * 1024 * 1024 }

    var needsLibrary: Bool {
        recoveryOnly || (document == nil && writable == nil && index.recent != ordinary.originalID)
    }
    var fixedPages: Bool { document != nil }
    var background: Background? { document?.background }
    // The immutable import and existing writer, only while this document is active.
    var openedPDF: PDFNotebook? { document?.book }
    var current: OriginalPageTurns {
        guard let book = document?.book else { return writable ?? ordinary }
        return OriginalPageTurns(originalID: book.package, writer: book.writer)
    }

    init(root: URL, blank: Data, reader: PDFReader,
         decode: @escaping @MainActor (Data) throws -> Void,
         prepare: @escaping @MainActor (PDFNotebook) throws -> Background) async throws {
        notebookRoot = root.appendingPathComponent("folio-notebooks", isDirectory: true)
        blankInk = blank
        directory = root.appendingPathComponent("folio-pdfs", isDirectory: true)
        indexURL = directory.appendingPathComponent("library.plist")
        imports = PDFImports(root: directory, reader: reader)
        self.reader = reader
        self.decode = decode
        self.prepare = prepare

        // Take the ordinary writer lock before reading the Library. A second
        // app instance must not register from a stale copy of this index.
        let writer = try InkNotebook(directory: root)
        let stored: Index?
        do {
            let bytes = try Data(contentsOf: indexURL)
            guard bytes.count <= Self.indexLimit else { throw PDFImportError.limit }
            diskIndex = bytes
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
        catalogGeneration = index.checkpoint
        if index.version == 4 {
            guard index.checkpoint != nil, index.digest?.count == 32,
                  try index.checksum(reader) == index.digest else { throw PDFImportError.mismatch }
        } else {
            guard index.checkpoint == nil, index.digest == nil, index.intent?.insertion == nil,
                  index.notebooks?.contains(where: { $0.assets != nil }) != true else { throw PDFImportError.mismatch }
        }
        guard (index.version == (index.notebooks == nil ? 1 : 2) ||
               ((3...4).contains(index.version) && index.notebooks != nil)),
              index.version >= 3 || (index.intent == nil && index.notebooks?.contains(where: {
                  $0.generation != nil || $0.restoreOrder != nil || $0.abandonedTargets != nil
              }) != true),
              index.ordinary == original, !record.pending,
              (index.notebooks ?? []).allSatisfy({ entry in
                  entry.validTargets && entry.fitsAssets() && !entry.title.isEmpty && !entry.order.isEmpty &&
                      Set(entry.order).count == entry.order.count &&
                      (entry.id != index.recent || entry.parked == nil)
              }),
              index.documents.allSatisfy({ entry in
                  entry.receipt.manifestSHA256.count == 32 && !entry.title.isEmpty &&
                      (1...PDFImports.maxPages).contains(entry.order.count) &&
                      Set(entry.order).count == entry.order.count &&
                      (entry.id != index.recent || entry.parked == nil)
              }) else { throw PDFImportError.mismatch }
        if let intent = index.intent {
            guard intent.book == index.recent,
                  let i = index.notebooks?.firstIndex(where: { $0.id == intent.book }),
                  let record = index.notebooks?[i], record.parked == nil,
                  intent.matches(record)
            else { throw PDFImportError.mismatch }
            do {
                let opened = try await load(record, intent: intent)
                var resolved = index
                guard let saved = opened.savedPage else { throw PDFImportError.mismatch }
                if opened.writer.orderGeneration == intent.generation {
                    resolved.notebooks?[i].order = saved.order
                    resolved.notebooks?[i].generation = intent.generation
                    resolved.notebooks?[i].restoreOrder = opened.writer.deleted?.before
                    resolved.notebooks?[i].applyMappings(intent)
                    resolved.intent = nil
                } else {
                    resolved.abandon(at: i)
                }
                guard valid(resolved, nil, opened) else { throw PDFImportError.mismatch }
                try Task.checkCancellation()
                #if PAGE_TRANSACTION_CHECK
                if RecoveryCheck.failCheckpoint { throw CocoaError(.fileWriteOutOfSpace) }
                #endif
                let restored = try await prepareMixed(resolved.notebooks![i], writer: opened.writer)
                try checkpoint(resolved)
                surfaces = restored
                writable = opened
            } catch {
                try Task.checkCancellation()
                // Retain the intent. Do not recover parked books, expose a
                // fallback page, or allow writes against an uncertain index.
                guard valid(index, nil, nil) else { throw PDFImportError.mismatch }
                recoveryOnly = true
                return
            }
        } else if let entry = index.notebooks?.first(where: { $0.id == index.recent }) {
            do {
                let opened = try await load(entry)
                surfaces = try await prepareMixed(entry, writer: opened.writer)
                writable = opened
            }
            catch { try Task.checkCancellation() }
        } else if index.recent != original {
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
        if var books = index.notebooks {
            for i in books.indices where books[i].id != index.recent && books[i].parked == nil {
                if let page = try? await load(books[i]).savedPage {
                    books[i].order = page.order
                    books[i].parked = page.pageID
                }
                try Task.checkCancellation()
            }
            index.notebooks = books
        }
        guard valid(index, document, writable) else { throw PDFImportError.mismatch }
    }

    private func load(_ entry: Writable, intent: Intent? = nil) async throws -> OriginalPageTurns {
        let root = notebookRoot.appendingPathComponent(entry.id.uuidString, isDirectory: true)
        // Never resume or seed an existing root. A missing index cannot mean blank.
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("folio-notebook.plist").path)
        else { throw PDFImportError.unavailable }
        let writer = try InkNotebook(directory: root)
        guard let id = writer.active, writer.contains(id) else { throw PDFImportError.mismatch }
        let snapshot = try await writer.pages.open(id)
        let turns = OriginalPageTurns(originalID: entry.id, writer: writer)
        var expected = entry
        if let intent {
            if writer.orderGeneration == intent.generation {
                expected.order = intent.after
                expected.generation = intent.generation
                expected.restoreOrder = intent.after.count < entry.order.count ? entry.order : nil
                if let asset = intent.insertion {
                    for page in asset.pages {
                        let overlay = try await writer.pages.loadSaved(page.id)
                        guard overlay.revision == 0, try reader.sha256(overlay.ink) == intent.blankDigest
                        else { throw PDFImportError.mismatch }
                        try decode(overlay.ink)
                    }
                }
                // A committed duplicate must still contain the staged archive
                // and paper under its own identity before recovery publishes it.
                for copy in intent.reservations {
                    let source = try await writer.pages.loadSaved(copy.source)
                    let duplicate = try await writer.pages.loadSaved(copy.target)
                    try decode(duplicate.ink)
                    func paper(_ id: UUID) throws -> PaperStyle {
                        try NotebookPaper.read(.init(book: entry.id, pageID: id,
                            session: writer.paperSession, order: intent.after, revision: 0), in: root)
                    }
                    guard duplicate.revision == 0, duplicate.ink == source.ink,
                          try paper(copy.source) == paper(copy.target) else { throw PDFImportError.mismatch }
                }
            }
            guard intent.revision == nil || intent.revision == snapshot.revision,
                  id == intent.active, turns.savedPage?.order == expected.order else { throw PDFImportError.mismatch }
        }
        guard let saved = turns.savedPage, writer.orderGeneration == expected.generation,
              writer.orderOwner == entry.id || (writer.orderOwner == nil && expected.generation == nil),
              saved.order.starts(with: expected.order),
              Set(saved.order).isDisjoint(with: expected.abandonedTargets ?? []),
              entry.parked == nil || (entry.parked == id && saved.order == entry.order),
              Set(saved.order).isSubset(of: try await writer.pages.list())
        else { throw PDFImportError.mismatch }
        guard writer.deleted?.before == expected.restoreOrder else { throw PDFImportError.mismatch }
        if let trash = writer.deleted {
            guard trash.generation == writer.orderGeneration, trash.remaining == saved.order,
                  trash.before.first == saved.order.first,
                  Set(trash.before).count == trash.before.count,
                  trash.before.count > saved.order.count,
                  trash.before.filter(Set(saved.order).contains) == saved.order,
                  Set(trash.before).isSubset(of: try await writer.pages.list()) else {
                throw PDFImportError.mismatch
            }
        }
        try decode(snapshot.archive)
        return turns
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
        let projected = project(index, document, writable, visit)
        guard recoveryOnly else { return projected }
        let labels = projected.items.map {
            SavedShelf.Item(id: $0.id, parentID: nil, title: $0.title, kind: .notebook, pageIDs: [])
        }
        return SavedShelf(visit: visit, items: labels, positions: [], recent: nil)
    }

    private func project(_ index: Index, _ live: Document?, _ notebook: OriginalPageTurns?, _ visit: UUID) -> SavedShelf {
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
        let saved = notebook?.savedPage
        for entry in index.notebooks ?? [] {
            let active = entry.id == saved?.book
            items.append(.init(id: entry.id, parentID: nil, title: entry.title, kind: .notebook,
                               pageIDs: active ? saved!.order : entry.order))
            if let id = active ? saved?.pageID : entry.parked {
                positions.append(.init(notebookID: entry.id, pageID: id, reachable: true))
            }
        }
        let recent = live != nil || saved != nil || index.recent == ordinary.originalID ? index.recent : nil
        return SavedShelf(visit: visit, items: items, positions: positions, recent: recent,
                          recoveryBook: ordinary.originalID)
    }

    private func valid(_ next: Index, _ live: Document?, _ notebook: OriginalPageTurns?) -> Bool {
        let shelf = project(next, live, notebook, UUID())
        return shelf.isValid && shelf.positions.contains { $0.notebookID == ordinary.originalID } &&
            (live == nil || next.recent == live?.book.package) &&
            (notebook == nil || next.recent == notebook?.savedPage?.book)
    }

    private func commit(_ next: Index, _ live: Document?, notebook: OriginalPageTurns? = nil,
                        admitted: @MainActor () -> Bool) throws {
        var next = next
        if let prior = document?.book,
           let i = next.documents.firstIndex(where: { $0.id == prior.package }) {
            next.documents[i].parked = prior.writer.active
        }
        if let page = writable?.savedPage,
           let i = next.notebooks?.firstIndex(where: { $0.id == page.book }) {
            next.notebooks?[i].order = page.order
            next.notebooks?[i].parked = page.pageID
        }
        try publish(next, live, notebook, admitted: admitted)
        document = live
        writable = notebook
        current.writer.renewPaperSession()
    }

    private func publish(_ next: Index, _ live: Document?, _ notebook: OriginalPageTurns?,
                         admitted: @MainActor () -> Bool) throws {
        guard valid(next, live, notebook) else { throw PDFImportError.mismatch }
        let (next, bytes) = try encoded(next)
        guard admitted(), !Task.isCancelled, current.savedPage != nil else { throw PDFImportError.unavailable }
        // No suspension, fallible work or second commit after publishing Continue.
        try requireCurrentIndex()
        try bytes.write(to: indexURL, options: .atomic)
        index = next
        diskIndex = bytes
        catalogGeneration = next.checkpoint ?? UUID()
    }

    func open(book: UUID, page: UUID, admitted: @MainActor () -> Bool) async throws {
        guard !recoveryOnly, !switching, index.intent == nil else { throw PDFImportError.unavailable }
        switching = true
        defer { switching = false }
        guard book != index.recent, admitted(),
              shelf(visit: UUID()).allows(folder: nil, book: book, page: page) else {
            throw PDFImportError.unavailable
        }
        var next = index
        next.recent = book
        let live: Document?
        var notebook: OriginalPageTurns?
        var preparedSurfaces = [UUID: Surface]()
        if let i = next.notebooks?.firstIndex(where: { $0.id == book }),
           let entry = next.notebooks?[i] {
            let opened = try await load(entry)
            guard opened.savedPage?.pageID == page else { throw PDFImportError.mismatch }
            next.notebooks?[i].parked = nil
            preparedSurfaces = try await prepareMixed(entry, writer: opened.writer)
            notebook = opened
            live = nil
        } else if book == ordinary.originalID {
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
        try commit(next, live, notebook: notebook, admitted: admitted)
        surfaces = preparedSurfaces
    }

    func createBlank(title: String, admitted: @MainActor () -> Bool) async throws {
        guard !recoveryOnly, !switching, index.intent == nil, !Task.isCancelled, !needsLibrary,
              !title.isEmpty, title.count <= 100, title.utf8.count <= 400,
              title == title.trimmingCharacters(in: .whitespacesAndNewlines),
              title.rangeOfCharacter(from: .controlCharacters) == nil,
              let origin = current.savedPage else { throw PDFImportError.unavailable }
        switching = true
        defer { switching = false }
        guard admitted() else { throw PDFImportError.unavailable }
        let id = UUID()
        let root = notebookRoot.appendingPathComponent(id.uuidString, isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: notebookRoot, withIntermediateDirectories: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        do {
            let writer = try InkNotebook(directory: root)
            try await writer.create(blank: blankInk)
            guard let first = writer.active else { throw PDFImportError.mismatch }
            let saved = try await writer.pages.open(first)
            guard saved.revision == 0, !saved.pending, saved.archive == blankInk else {
                throw PDFImportError.mismatch
            }
            try decode(saved.archive)
            var next = index
            // v1 readers would silently drop new fields on their next write.
            next.version = max(next.version, 2)
            next.notebooks = (next.notebooks ?? []) + [
                Writable(id: id, title: title, order: [first], parked: nil)
            ]
            // Register and select in one publication so a failed open cannot leave a duplicate on retry.
            next.recent = id
            let created = OriginalPageTurns(originalID: id, writer: writer)
            try commit(next, nil, notebook: created, admitted: { admitted() && current.savedPage == origin })
            surfaces = [:]
        } catch {
            // An uncertain write may already have published this ID.
            if definitelyUnlisted(id) { try? files.removeItem(at: root) }
            throw error
        }
    }

    func addPDF(from file: URL, admitted: @MainActor () -> Bool) async throws {
        guard !recoveryOnly, !switching, index.intent == nil else { throw PDFImportError.unavailable }
        switching = true
        defer { switching = false }
        guard admitted(), current.savedPage != nil else { throw PDFImportError.unavailable }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let receipt = try await imports.publish(from: file)
        do {
            try await register(receipt, file: file, admitted: admitted)
        } catch {
            // Only undo this call's fresh package. If visibility of an
            // interrupted index write is uncertain, preserve its bytes.
            if definitelyUnlisted(receipt.package) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(receipt.package.uuidString))
            }
            throw error
        }
    }

    private func definitelyUnlisted(_ id: UUID) -> Bool {
        func absent(_ catalog: Index) -> Bool {
            !catalog.documents.contains(where: { $0.id == id }) &&
                !(catalog.notebooks ?? []).contains(where: { $0.id == id })
        }
        guard absent(index) else { return false }
        do {
            let disk = try PropertyListDecoder().decode(Index.self, from: Data(contentsOf: indexURL))
            return disk.version == index.version && disk.ordinary == index.ordinary &&
                absent(disk)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return index.documents.isEmpty && index.notebooks == nil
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
        let existing = Set(index.documents.map(\.title) + (index.notebooks ?? []).map(\.title) + ["My notebook"])
        var number = 2
        while existing.contains(title) {
            title = "\(stem) (\(number))"
            number += 1
        }
        var next = index
        next.documents.append(Entry(receipt: receipt, title: title, order: book.pages.map(\.id)))
        next.recent = receipt.package
        try commit(next, live, admitted: admitted)
        surfaces = [:]
    }

    private func encoded(_ value: Index) throws -> (Index, Data) {
        var next = value
        if next.version == 4 {
            next.checkpoint = UUID()
            next.digest = try next.checksum(reader)
        }
        let bytes = try PropertyListEncoder().encode(next)
        guard bytes.count <= Self.indexLimit else { throw PDFImportError.limit }
        return (next, bytes)
    }

    // Under the Library writer lock compare the exact last committed bytes,
    // including reservations. Never roll back over a replacement catalog.
    private func requireCurrentIndex() throws {
        do {
            let bytes = try Data(contentsOf: indexURL)
            guard bytes == diskIndex else { throw PDFImportError.mismatch }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile && diskIndex == nil {
            return // first publication
        } catch {
            recoveryOnly = true
            writable?.writer.fenceOrder()
            throw error
        }
    }

    private func checkpoint(_ value: Index, reservation: Bool = false) throws {
        let (next, bytes) = try encoded(value)
        try requireCurrentIndex()
        try bytes.write(to: indexURL, options: .atomic)
        index = next
        diskIndex = bytes
        if !reservation { catalogGeneration = next.checkpoint ?? UUID() }
    }

    // Resolve each immutable source once. Every visible or restorable PDF
    // overlay needs a binding before the writer can become current.
    private func prepareMixed(_ entry: Writable, writer: InkNotebook) async throws -> [UUID: Surface] {
        var result = [UUID: Surface]()
        let membership = Set(entry.restoreOrder ?? entry.order)
        for asset in entry.assets ?? [] {
            let original = try await imports.asset(asset.receipt)
            guard original.source.count == asset.bytes, asset.pages.starts(with: original.pages)
            else { throw PDFImportError.mismatch }
            let book = PDFNotebook(package: entry.id, writer: writer, source: original.source,
                                   pages: asset.pages, mixedAsset: asset.receipt.package)
            let surface = Surface(book: book, background: try prepare(book))
            for page in asset.pages {
                guard membership.contains(page.id), original.pages.indices.contains(page.sourceIndex),
                      original.pages[page.sourceIndex].geometry == page.geometry,
                      result.updateValue(surface, forKey: page.id) == nil,
                      !FileManager.default.fileExists(atPath: writer.paperDirectory
                          .appendingPathComponent("folio-paper-\(page.id.uuidString).v1").path)
                else { throw PDFImportError.mismatch }
            }
        }
        return result
    }

    var canInsertPDF: Bool {
        guard !recoveryOnly, !switching, index.intent == nil, canOrganizePages, let live = writable,
              live.writer.deleted == nil, let page = live.savedPage else { return false }
        return page.order.count < PDFImports.maxPages
    }

    @discardableResult
    func insertPDF(from file: URL, after page: NotebookRoutes.Page, atEnd: Bool,
                   admitted: @MainActor () -> Bool) async throws -> (count: Int, first: UUID) {
        func step(_ label: String) throws {
            #if PAGE_TRANSACTION_CHECK
            try orderCheckpoint(label)
            #endif
        }
        guard canInsertPDF, let live = writable, live.savedPage == page,
              let anchor = page.order.firstIndex(of: page.pageID),
              let i = index.notebooks?.firstIndex(where: { $0.id == page.book }),
              let record = index.notebooks?[i], record.parked == nil, record.restoreOrder == nil,
              page.order.starts(with: record.order), record.generation == live.writer.orderGeneration
        else { throw PDFImportError.unavailable }
        switching = true
        defer { switching = false }
        let writer = live.writer
        func recheck() throws {
            guard !Task.isCancelled, admitted(), live.savedPage == page, writer.canChangeOrder,
                  writer.deleted == nil, writer.orderGeneration == record.generation
            else { throw PDFImportError.unavailable }
            try requireCurrentIndex()
        }
        try recheck()
        let source = try await imports.capture(file)
        let targets = source.pages.map(\.id)
        guard let first = targets.first, targets.count + page.order.count <= PDFImports.maxPages,
              record.fitsAssets(adding: source.source.count)
        else { throw PDFImportError.limit }
        let all = Set(targets + [source.receipt.package])
        let known = Set(try await writer.pages.list())
        guard all.count == targets.count + 1, all.isDisjoint(with: index.occupied()),
              all.isDisjoint(with: ordinary.savedPage?.order ?? []), all.isDisjoint(with: known),
              Set(page.order).isSubset(of: known) else { throw PDFImportError.mismatch }
        var after = page.order
        after.insert(contentsOf: targets, at: atEnd ? after.count : anchor + 1)
        let asset = Asset(receipt: source.receipt, bytes: source.source.count, pages: source.pages)
        let intent = Intent(book: page.book, active: page.pageID, generation: UUID(), after: after,
                            reservations: [], insertion: asset, atEnd: atEnd, revision: page.revision,
                            blankDigest: try reader.sha256(blankInk))
        var reserved = index
        reserved.version = 4
        reserved.notebooks?[i].order = page.order
        reserved.intent = intent
        var final = reserved
        final.notebooks?[i].order = after
        final.notebooks?[i].generation = intent.generation
        final.notebooks?[i].applyMappings(intent)
        final.intent = nil
        let publication = try encoded(final)
        try step("before")
        try recheck()
        do { try checkpoint(reserved, reservation: true) }
        catch { writer.fenceOrder(); throw error }
        defer {
            if !writer.orderUncertain && index.intent != nil {
                var rollback = reserved
                rollback.abandon(at: i)
                do { try checkpoint(rollback) } catch { writer.fenceOrder() }
            }
        }
        try step("intent")
        try await imports.publish(source)
        try step("asset")
        try decode(blankInk)
        for (k, id) in targets.enumerated() {
            try recheck()
            try await writer.pages.prepareCreation(id: id, archive: blankInk)
            try step("ink\(k)")
            let overlay = try await writer.pages.loadSaved(id)
            guard overlay.revision == 0, overlay.ink == blankInk else { throw PDFImportError.mismatch }
        }
        let updated = try await prepareMixed(final.notebooks![i], writer: writer)
        guard let active = writer.pages.snapshot(for: page.pageID), !active.pending else {
            throw PDFImportError.unavailable
        }
        let saved = try await writer.pages.loadSaved(page.pageID)
        guard saved.revision == page.revision, saved.ink == active.archive else { throw PDFImportError.mismatch }
        try step("ready")
        try recheck()
        try writer.bindOrder(to: page.book)
        try writer.installOrder(after, generation: intent.generation, tombstone: nil) {
            try step("writer")
            try requireCurrentIndex()
            try publication.1.write(to: indexURL, options: .atomic)
            index = publication.0
            diskIndex = publication.1
            catalogGeneration = index.checkpoint
            try step("catalog")
        }
        surfaces = updated
        try step("installed")
        return (targets.count, first)
    }

    enum Operation {
        case edit(PageSelection, PageSelection.Action)
        case restore(NotebookRoutes.Page, UUID)
    }

    var canOrganizePages: Bool {
        guard let live = writable, live.originalID == index.recent else { return false }
        return live.writer.canChangeOrder && live.savedPage != nil
    }

    var pageTrashGeneration: UUID? { writable?.writer.deleted?.generation }
    var pageOrderNeedsRecovery: Bool { recoveryOnly || writable?.writer.orderUncertain == true }

    #if PAGE_TRANSACTION_CHECK
    var orderCheckpoint: (String) throws -> Void = { _ in }
    #endif

    /// Called inside the same input fence as page turns. The writer index is
    /// authoritative. Persist a matching intent before creating any copy file.
    func organize(_ operation: Operation, admitted: @MainActor () -> Bool) async throws {
        func step(_ label: String) throws {
            #if PAGE_TRANSACTION_CHECK
            try orderCheckpoint(label)
            #endif
        }
        defer { if case .edit(let draft, _) = operation { draft.cancel() } }
        guard !recoveryOnly, !switching, index.intent == nil, let live = writable, let from = live.savedPage,
              live.originalID == index.recent, live.writer.canChangeOrder,
              let i = index.notebooks?.firstIndex(where: { $0.id == index.recent }),
              let record = index.notebooks?[i], record.parked == nil,
              from.order.starts(with: record.order), record.generation == live.writer.orderGeneration,
              record.restoreOrder == live.writer.deleted?.before
        else { throw PDFImportError.unavailable }
        switching = true
        defer { switching = false }
        let writer = live.writer
        let generation = UUID()
        let after: [UUID]
        var copies = [PageSelection.Copy]()
        var trash: InkNotebook.Deleted?
        switch operation {
        case .edit(let draft, let action):
            guard let plan = draft.finish(action, current: .page(from), fixedPages: false,
                     admitted: admitted() && writer.deleted == nil) else { throw PDFImportError.unavailable }
            after = plan.order
            copies = plan.copies
            if !plan.removals.isEmpty {
                trash = .init(generation: generation, before: from.order, remaining: after)
            }
        case .restore(let page, let token):
            guard page == from, let deleted = writer.deleted, deleted.generation == token,
                  token == writer.orderGeneration, deleted.remaining == from.order,
                  deleted.before.filter(Set(from.order).contains) == from.order,
                  deleted.before.count > from.order.count else { throw PDFImportError.mismatch }
            after = deleted.before
        }

        let known = Set(try await writer.pages.list())
        guard let active = writer.pages.snapshot(for: from.pageID) else { throw PDFImportError.mismatch }
        let savedActive = try await writer.pages.loadSaved(from.pageID)
        guard !active.pending, savedActive.revision == from.revision, savedActive.ink == active.archive
        else { throw PDFImportError.mismatch }
        let targets = copies.map(\.target)
        guard Set(after).isDisjoint(with: record.abandonedTargets ?? []),
              Set(from.order).isSubset(of: known), known.isDisjoint(with: targets),
              Set(after).isSubset(of: known.union(targets))
        else { throw PDFImportError.mismatch }
        func recheck() throws {
            guard !Task.isCancelled, admitted(), live.savedPage == from, writer.canChangeOrder
            else { throw PDFImportError.unavailable }
            try requireCurrentIndex()
        }
        func view(_ id: UUID) -> NotebookRoutes.Page {
            .init(book: from.book, pageID: id, session: from.session, order: after, revision: 0)
        }
        // v3 prevents a v2 reader from silently dropping the intent or generation.
        var reserved = index
        reserved.version = max(reserved.version, 3)
        reserved.notebooks?[i].order = from.order
        reserved.intent = Intent(book: from.book, active: from.pageID, generation: generation,
                                 after: after, reservations: copies.map { Copy(source: $0.source, target: $0.target) })
        var final = reserved
        final.notebooks?[i].order = after
        final.notebooks?[i].generation = generation
        final.notebooks?[i].restoreOrder = trash?.before
        final.notebooks?[i].applyMappings(reserved.intent!)
        final.intent = nil
        let updated = try await prepareMixed(final.notebooks![i], writer: writer)
        try recheck()
        do {
            try checkpoint(reserved, reservation: true)
        } catch {
            writer.fenceOrder()
            throw error
        }
        // If admission expires while staging, revert the reservation. Copy
        // files remain unlisted. Ambiguous writer writes instead require reopen.
        defer {
            if !writer.orderUncertain && index.intent != nil {
                var rollback = reserved
                rollback.abandon(at: i)
                do { try checkpoint(rollback) } catch { writer.fenceOrder() }
            }
        }
        try writer.bindOrder(to: from.book)
        try step("intent")
        for (k, copy) in copies.enumerated() {
            let source = try await writer.pages.loadSaved(copy.source)
            if let cached = writer.pages.snapshot(for: copy.source) {
                guard !cached.pending, cached.archive == source.ink,
                      cached.revision == source.revision else { throw PDFImportError.mismatch }
            }
            let paper = try NotebookPaper.read(view(copy.source), in: writer.paperDirectory)
            try decode(source.ink)
            try recheck()
            try await writer.pages.prepareCreation(id: copy.target, archive: source.ink)
            try step("ink\(k)")
            let saved = try await writer.pages.loadSaved(copy.target)
            guard saved.ink == source.ink, saved.revision == 0 else { throw PDFImportError.mismatch }
            if surfaces[copy.source] == nil {
                try NotebookPaper.duplicate(paper, to: view(copy.target), in: writer.paperDirectory)
            }
            try step("paper\(k)")
            let verify = try await writer.pages.loadSaved(copy.source)
            guard verify.revision == source.revision, verify.ink == source.ink,
                  try NotebookPaper.read(view(copy.source), in: writer.paperDirectory) == paper
            else { throw PDFImportError.mismatch }
        }
        for id in Set(after).subtracting(from.order) {
            let saved = try await writer.pages.loadSaved(id)
            try decode(saved.ink)
            _ = try NotebookPaper.read(view(id), in: writer.paperDirectory)
        }
        try step("ready")
        try recheck()
        try writer.installOrder(after, generation: generation, tombstone: trash) {
            try step("writer")
            try checkpoint(final)
            try step("catalog")
        }
        surfaces = updated
    }

    func turn(_ request: NotebookRoutes.Request, admitted: @MainActor () -> Bool)
        async throws -> NotebookRoutes.Acknowledgment {
        guard let document else { return .refused }
        return try await document.turns.apply(request, admitted: admitted)
    }
}
