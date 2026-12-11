import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct LibraryItem: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case folder, notebook }

    public let id: UUID
    public let kind: Kind
    public fileprivate(set) var title: String
    public fileprivate(set) var parentID: UUID?
    public fileprivate(set) var pageIDs: [UUID] = []
}

public struct LibrarySnapshot: Equatable, Sendable {
    public let items: [LibraryItem]

    public func children(of parentID: UUID?) -> [LibraryItem] {
        items.filter { $0.parentID == parentID }
    }
}

public enum LibraryAction: Sendable {
    case create(LibraryItem.Kind, title: String, parentID: UUID?)
    case rename(UUID, title: String)
    case move(UUID, parentID: UUID?)
    case appendPage(UUID, notebookID: UUID)
    case reorderPage(UUID, notebookID: UUID, toIndex: Int)
}

public struct LibraryOutcome: Equatable, Sendable {
    public let itemID: UUID
    public let snapshot: LibrarySnapshot
}

public enum LibraryError: Error, Equatable {
    case alreadyOpen, invalidCatalog, unsupportedFormat, writeFailed
    case invalidTitle, duplicateTitle, missingItem, invalidParent, cycle
    case notNotebook, duplicatePage, missingPage, invalidIndex
}

private struct Catalog: Codable {
    let format: Int
    var items: [LibraryItem]

    private struct Name: Hashable {
        let parentID: UUID?
        let title: String
    }

    static func trimmed(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Check the same invariants on disk and on the proposed next snapshot.
    func validate() throws {
        let folders = Set(items.filter { $0.kind == .folder }.map(\.id))
        var ids = Set<UUID>()
        var names = Set<Name>()
        var pages = Set<UUID>()
        var parents = [UUID: UUID]()
        for item in items {
            guard ids.insert(item.id).inserted else { throw LibraryError.invalidCatalog }
            guard !item.title.isEmpty, item.title == Self.trimmed(item.title) else {
                throw LibraryError.invalidTitle
            }
            let name = Name(parentID: item.parentID, title: item.title.lowercased())
            guard names.insert(name).inserted else { throw LibraryError.duplicateTitle }
            if let parent = item.parentID {
                guard folders.contains(parent) else { throw LibraryError.invalidParent }
                parents[item.id] = parent
            }
            guard item.kind == .notebook || item.pageIDs.isEmpty else { throw LibraryError.notNotebook }
            for page in item.pageIDs {
                guard pages.insert(page).inserted else { throw LibraryError.duplicatePage }
            }
        }
        var checked = Set<UUID>()
        for folder in folders {
            var path = Set<UUID>()
            var cursor: UUID? = folder
            while let id = cursor, !checked.contains(id) {
                guard path.insert(id).inserted else { throw LibraryError.cycle }
                cursor = parents[id]
            }
            checked.formUnion(path)
        }
    }

    private func index(_ id: UUID) throws -> Int {
        guard let i = items.firstIndex(where: { $0.id == id }) else { throw LibraryError.missingItem }
        return i
    }

    mutating func perform(_ action: LibraryAction) throws -> UUID {
        switch action {
        case let .create(kind, title, parentID):
            let id = UUID()
            items.append(LibraryItem(id: id, kind: kind, title: Self.trimmed(title), parentID: parentID))
            return id
        case let .rename(id, title):
            items[try index(id)].title = Self.trimmed(title)
            return id
        case let .move(id, parentID):
            items[try index(id)].parentID = parentID
            return id
        case let .appendPage(page, id):
            items[try index(id)].pageIDs.append(page)
            return id
        case let .reorderPage(page, id, destination):
            let i = try index(id)
            guard items[i].kind == .notebook else { throw LibraryError.notNotebook }
            guard let source = items[i].pageIDs.firstIndex(of: page) else { throw LibraryError.missingPage }
            guard items[i].pageIDs.indices.contains(destination) else { throw LibraryError.invalidIndex }
            items[i].pageIDs.remove(at: source)
            items[i].pageIDs.insert(page, at: destination)
            return id
        }
    }
}

/// One writer per catalog directory. No ink files are opened or created here.
public actor LibraryStore {
    private let lock: FileHandle
    private let url: URL
    private var catalog: Catalog

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent(".folio-library.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        lock = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw LibraryError.alreadyOpen }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        url = directory.appendingPathComponent("folio-library.plist")
        let bytes: Data
        do {
            bytes = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            catalog = Catalog(format: 1, items: [])
            return
        }
        guard let stored = try? PropertyListDecoder().decode(Catalog.self, from: bytes) else {
            throw LibraryError.invalidCatalog
        }
        guard stored.format == 1 else { throw LibraryError.unsupportedFormat }
        try stored.validate()
        catalog = stored
    }

    public func snapshot() -> LibrarySnapshot { LibrarySnapshot(items: catalog.items) }

    @discardableResult
    public func apply(_ action: LibraryAction) throws -> LibraryOutcome {
        var next = catalog
        let id = try next.perform(action)
        try next.validate()
        if next.items != catalog.items {
            do {
                let bytes = try PropertyListEncoder().encode(next)
                try bytes.write(to: url, options: .atomic)
            } catch {
                throw LibraryError.writeFailed
            }
            catalog = next
        }
        return LibraryOutcome(itemID: id, snapshot: snapshot())
    }
}
