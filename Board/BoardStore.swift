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
              let size = values.fileSize, size <= 16_777_216 else { throw BoardFault.invalid }
        let document = try PropertyListDecoder().decode(BoardDocument.self, from: Data(contentsOf: url))
        try document.validate()
        guard document.id == id else { throw BoardFault.invalid }
        return document
    }
    func list() throws -> [(id: UUID,title: String)] {
        let names = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return try names.filter { $0.pathExtension == "folio-board" }.map {
            guard let id = UUID(uuidString: $0.deletingPathExtension().lastPathComponent) else { throw BoardFault.invalid }
            return (id,try load(id).title)
        }.sorted { ($0.title,$0.id.uuidString) < ($1.title,$1.id.uuidString) }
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
        let fd = open(directory.appendingPathComponent(".writer").path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw BoardFault.busy }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw BoardFault.busy }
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
