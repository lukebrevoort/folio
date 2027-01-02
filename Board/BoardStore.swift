import Foundation

#if canImport(CoreGraphics)
    import CoreGraphics
#endif
#if os(Linux)
    import Glibc
#else
    import Darwin
#endif

/// A board file is its own catalog entry. No notebook catalog or page transaction participates.
actor BoardStore {
    private let directory: URL
    init(root: URL) throws {
        directory = root.appendingPathComponent("folio-boards", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw BoardFault.invalid
        }
    }
    private func file(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("folio-board")
    }
    func load(_ id: UUID) throws -> BoardDocument {
        let url = file(id)
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, size <= 16_777_216
        else { throw BoardFault.invalid }
        let document = try PropertyListDecoder().decode(BoardDocument.self, from: Data(contentsOf: url))
        try document.validate()
        guard document.id == id else { throw BoardFault.invalid }
        return document
    }
    func list() throws -> (entries: [(id: UUID, title: String)], unavailable: Int) {
        let names = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)
        var entries: [(id: UUID, title: String)] = []
        var unavailable = 0
        for url in names where url.pathExtension == "folio-board" {
            let name = url.deletingPathExtension().lastPathComponent
            guard let id = UUID(uuidString: name), id.uuidString == name,
                let board = try? load(id)
            else {
                unavailable += 1
                continue
            }
            entries.append((id, board.title))
        }
        entries.sort { ($0.title, $0.id.uuidString) < ($1.title, $1.id.uuidString) }
        return (entries, unavailable)
    }
    func create(title: String) throws -> BoardDocument {
        try write(BoardDocument(title: title), creating: true)
    }
    func save(_ document: BoardDocument, camera: BoardCamera) throws -> BoardDocument {
        var next = document
        next.camera = camera
        return try write(next, creating: false)
    }
    private func write(_ document: BoardDocument, creating: Bool) throws -> BoardDocument {
        try document.validate()
        return try locked {
            let target = file(document.id)
            if creating {
                guard !FileManager.default.fileExists(atPath: target.path) else { throw BoardFault.stale }
            } else {
                guard try load(document.id).revision == document.revision else { throw BoardFault.stale }
            }
            guard document.revision < UInt64.max else { throw BoardFault.limit }
            var next = document
            next.revision += 1
            let data = try PropertyListEncoder().encode(next)
            guard data.count <= 16_777_216 else { throw BoardFault.limit }
            try data.write(to: target, options: .atomic)
            return next
        }
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        let fd = open(directory.appendingPathComponent(".writer").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw BoardFault.busy }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw BoardFault.busy }
        return try body()
    }

    func saveObject(_ item: BoardObject) throws {
        try item.validate()
        let data = try PropertyListEncoder().encode(item)
        guard data.count <= 2_097_152 else { throw BoardFault.limit }
        try locked {
            let url = directory.appendingPathComponent(item.id.uuidString + ".folio-object")
            guard !FileManager.default.fileExists(atPath: url.path) else { throw BoardFault.stale }
            try data.write(to: url, options: .atomic)
        }
    }

    private func readObject(_ url: URL) throws -> BoardObject {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey, .isRegularFileKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true,
            let size = values.fileSize, size <= 2_097_152
        else { throw BoardFault.invalid }
        let item = try PropertyListDecoder().decode(BoardObject.self, from: Data(contentsOf: url))
        guard item.id.uuidString == url.deletingPathExtension().lastPathComponent else {
            throw BoardFault.invalid
        }
        try item.validate()
        return item
    }

    func objects() throws -> (items: [BoardObject], unavailable: Int) {
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        var items = [BoardObject]()
        var unavailable = 0
        for url in urls where url.pathExtension == "folio-object" {
            guard let item = try? readObject(url) else {
                unavailable += 1
                continue
            }
            items.append(item)
        }
        items.sort { ($0.title, $0.id.uuidString) < ($1.title, $1.id.uuidString) }
        return (items, unavailable)
    }
}
