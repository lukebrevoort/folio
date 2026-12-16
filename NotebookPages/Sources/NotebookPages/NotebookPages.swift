import Foundation
#if canImport(FolioLibrary)
import FolioLibrary
import FolioStorage
#endif

public struct PageCreation: Codable, Equatable, Sendable {
    public let notebookID: UUID
    public let pageID: UUID
}

public enum PageCreationError: Error, Equatable {
    case busy, unsafePath, invalidNotebook, wrongOwner, staleCreation, archiveConflict
    case attachmentRequiresCreation
}

/// Own the LibraryStore exclusively so no caller can append between validation and publication.
public actor NotebookPages {
    private let library: LibraryStore
    private let root: URL
    private let receipt: URL
    private var creating = false

    public init(appData: URL) throws {
        guard appData.isFileURL else { throw PageCreationError.unsafePath }
        root = appData.appendingPathComponent("folio-library", isDirectory: false)
        try Self.check(root, type: .typeDirectory)
        try Self.check(root.appendingPathComponent("folio-library.plist", isDirectory: false), type: .typeRegular)
        try Self.check(root.appendingPathComponent(".folio-library.lock", isDirectory: false), type: .typeRegular)
        receipt = root.appendingPathComponent("last-creation.plist")
        library = try LibraryStore(directory: root)
    }

    public func snapshot() async -> LibrarySnapshot { await library.snapshot() }

    public func place(_ request: LibraryPlacement, in path: [UUID],
                      expecting displayed: LibrarySnapshot) async throws -> LibraryOutcome {
        try await library.place(request, in: path, expecting: displayed)
    }

    @discardableResult
    public func apply(_ action: LibraryAction) async throws -> LibraryOutcome {
        if case .appendPage = action { throw PageCreationError.attachmentRequiresCreation }
        return try await library.apply(action)
    }

    /// A receipt survives acknowledgement loss. Membership in the catalog means committed.
    public func lastCreation() throws -> PageCreation? {
        guard try Self.check(receipt, type: .typeRegular) else { return nil }
        return try PropertyListDecoder().decode(PageCreation.self, from: Data(contentsOf: receipt))
    }

    /// Call only for a new user action. Resume a known attempt with finish instead.
    public func reserve(in notebookID: UUID) async throws -> PageCreation {
        guard !creating else { throw PageCreationError.busy }
        creating = true
        defer { creating = false }
        let state = await library.snapshot()
        guard state.items.contains(where: { $0.id == notebookID && $0.kind == .notebook }) else {
            throw PageCreationError.invalidNotebook
        }
        if let last = try lastCreation(), try !Self.attached(last, in: state) {
            guard last.notebookID == notebookID else { throw PageCreationError.busy }
            return last
        }
        let ticket = PageCreation(notebookID: notebookID, pageID: UUID())
        guard try !Self.attached(ticket, in: state) else { throw PageCreationError.archiveConflict }
        let directory = try pageDirectory(notebookID)
        let store = try PageStore(directory: directory)
        guard try await !store.pageIDs().contains(ticket.pageID) else { throw PageCreationError.archiveConflict }
        try PropertyListEncoder().encode(ticket).write(to: receipt, options: .atomic)
        return ticket
    }

    /// The initial archive must be reproducible on retry. Never reconstruct a committed page.
    public func finish(_ ticket: PageCreation, initialArchive: Data) async throws -> LibrarySnapshot {
        guard !creating else { throw PageCreationError.busy }
        creating = true
        defer { creating = false }
        let state = await library.snapshot()
        let published = try Self.attached(ticket, in: state)
        if !published {
            guard try lastCreation() == ticket else { throw PageCreationError.staleCreation }
        }
        let directory = try pageDirectory(ticket.notebookID)
        let file = directory.appendingPathComponent(ticket.pageID.uuidString + ".folio-page")
        let store = try PageStore(directory: directory)
        let exists = try Self.check(file, type: .typeRegular)
        if published {
            _ = try await store.load(ticket.pageID)
            return state
        }
        let page: StoredPage
        if exists {
            page = try await store.load(ticket.pageID)
        } else {
            page = try await store.createIfMissing(id: ticket.pageID, ink: initialArchive)
        }
        guard page.revision == 0, page.ink == initialArchive else { throw PageCreationError.archiveConflict }
        // Keep the page writer lock until the catalog write has completed, including on error.
        defer { withExtendedLifetime(store) {} }
        return try await library.apply(.appendPage(ticket.pageID, notebookID: ticket.notebookID)).snapshot
    }

    private static func attached(_ ticket: PageCreation, in state: LibrarySnapshot) throws -> Bool {
        guard state.items.contains(where: { $0.id == ticket.notebookID && $0.kind == .notebook }) else {
            throw PageCreationError.invalidNotebook
        }
        guard let owner = state.items.first(where: { $0.pageIDs.contains(ticket.pageID) }) else { return false }
        guard owner.id == ticket.notebookID else { throw PageCreationError.wrongOwner }
        return true
    }

    nonisolated var readingPositionsURL: URL { root.appendingPathComponent("reading-positions.plist") }

    // Activation must never create a missing file or adopt a page by scanning a directory.
    func existingDirectory(for book: UUID, page: UUID) async throws -> URL {
        let state = await library.snapshot()
        guard state.items.contains(where: { $0.id == book && $0.kind == .notebook && $0.pageIDs.contains(page) })
        else { throw PageCreationError.wrongOwner }
        let directory = try pageDirectory(book)
        let file = directory.appendingPathComponent(page.uuidString + ".folio-page", isDirectory: false)
        guard try Self.check(file, type: .typeRegular) else { throw PageCreationError.archiveConflict }
        return directory
    }

    private func pageDirectory(_ id: UUID) throws -> URL {
        let directory = root.appendingPathComponent(id.uuidString, isDirectory: false)
        try Self.check(root, type: .typeDirectory)
        try Self.check(directory, type: .typeDirectory)
        try Self.check(directory.appendingPathComponent(".writer", isDirectory: false), type: .typeRegular)
        return directory
    }

    /// Do not follow aliases into the default notebook or another notebook's directory.
    @discardableResult
    static func check(_ url: URL, type: FileAttributeType) throws -> Bool {
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attrs[.type] as? FileAttributeType == type else { throw PageCreationError.unsafePath }
            return true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return false
        }
    }
}
