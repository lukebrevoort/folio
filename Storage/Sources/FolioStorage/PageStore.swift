import Darwin
import Foundation

public enum PageStoreError: Error {
    case alreadyOpen, invalidRecord, unsupportedFormat, exhaustedRevision
}

/// A page revision and its original, opaque ink archive are replaced together.
public struct StoredPage: Codable, Sendable {
    public let id: UUID
    public let revision: UInt64
    public let ink: Data
    fileprivate let format: Int

    fileprivate init(id: UUID, revision: UInt64, ink: Data) {
        self.id = id
        self.revision = revision
        self.ink = ink
        self.format = 1
    }
}

public struct PendingPageSave: Sendable {
    fileprivate let session: UUID
    fileprivate let token = UUID()
    fileprivate let page: StoredPage
    public var revision: UInt64 { page.revision }
}

// Held only by the writer that owns this erase, never serialized.
struct EraseReceipt: Sendable {
    fileprivate let save: PendingPageSave
    fileprivate let original: Data
    var revision: UInt64 { save.revision }
}

/// A single writer owns a local directory. Prepare each save in edit order,
/// before scheduling work that may finish after a page switch.
public actor PageStore {
    private let directory: URL
    private let descriptor: Int32
    private let session = UUID()
    private var issued: [UUID: (revision: UInt64, token: UUID)] = [:]

    public init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.appendingPathComponent(".writer").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            if code == EWOULDBLOCK { throw PageStoreError.alreadyOpen }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        self.descriptor = descriptor
        self.directory = directory
    }

    deinit { close(descriptor) }

    private func url(for id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("folio-page")
    }

    private func write(_ page: StoredPage) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(page).write(to: url(for: page.id), options: .atomic)
    }

    public func create(ink: Data) throws -> StoredPage {
        try create(id: UUID(), ink: ink)
    }

    /// Resume a page identity reserved by the notebook without replacing existing ink.
    public func createIfMissing(id: UUID, ink: Data) throws -> StoredPage {
        do {
            return try load(id)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return try create(id: id, ink: ink)
        }
    }

    private func create(id: UUID, ink: Data) throws -> StoredPage {
        let page = StoredPage(id: id, revision: 0, ink: ink)
        try write(page)
        return page
    }

    /// Discovery returns identities only. The notebook catalog owns page order.
    public func pageIDs() throws -> [UUID] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "folio-page" }
            .map {
                guard let id = UUID(uuidString: $0.deletingPathExtension().lastPathComponent) else {
                    throw PageStoreError.invalidRecord
                }
                return id
            }
    }

    public func load(_ id: UUID) throws -> StoredPage {
        try decode(Data(contentsOf: url(for: id)), for: id)
    }

    private func decode(_ data: Data, for id: UUID) throws -> StoredPage {
        let page = try PropertyListDecoder().decode(StoredPage.self, from: data)
        guard page.format == 1 else { throw PageStoreError.unsupportedFormat }
        guard page.id == id else { throw PageStoreError.invalidRecord }
        return page
    }

    public func prepare(page id: UUID, ink: Data) throws -> PendingPageSave {
        let base = try issued[id]?.revision ?? load(id).revision
        guard base < UInt64.max else { throw PageStoreError.exhaustedRevision }
        let page = StoredPage(id: id, revision: base + 1, ink: ink)
        let save = PendingPageSave(session: session, page: page)
        issued[id] = (page.revision, save.token)
        return save
    }

    // The writer submits one contact's samples in order. Keep its exact
    // starting record, including the encoding. Only the latest receipt can
    // correct it, even when a later edit reuses a cancelled revision.
    func saveErase(page id: UUID, ink: Data, replacing original: Data, revision: UInt64,
                   correcting receipt: EraseReceipt?) throws -> EraseReceipt {
        let bytes = try Data(contentsOf: url(for: id))
        let current = try decode(bytes, for: id)
        if let receipt {
            guard owns(receipt, current) else { throw PageStoreError.invalidRecord }
        } else {
            guard current.revision == revision, current.ink == original,
                  issued[id]?.revision ?? revision == revision else { throw PageStoreError.invalidRecord }
        }
        let base = receipt?.revision ?? revision
        guard base < UInt64.max else { throw PageStoreError.exhaustedRevision }
        let page = StoredPage(id: id, revision: base + 1, ink: ink)
        let save = PendingPageSave(session: session, page: page)
        try write(page)
        issued[id] = (page.revision, save.token)
        return EraseReceipt(save: save, original: receipt?.original ?? bytes)
    }

    private func owns(_ receipt: EraseReceipt, _ current: StoredPage) -> Bool {
        let save = receipt.save
        return save.session == session && issued[current.id]?.token == save.token
            && current.id == save.page.id && current.revision == save.revision && current.ink == save.page.ink
    }

    func retractErase(_ receipt: EraseReceipt) throws -> UInt64 {
        let id = receipt.save.page.id
        guard try owns(receipt, load(id)) else { throw PageStoreError.invalidRecord }
        let original = try decode(receipt.original, for: id)
        try receipt.original.write(to: url(for: id), options: .atomic)
        issued[id] = nil
        return original.revision
    }

    /// Returns false for a superseded save or a ticket from an earlier opening.
    /// After an I/O error the caller can retry the same ticket until superseded.
    @discardableResult public func commit(_ save: PendingPageSave) throws -> Bool {
        let page = save.page
        guard save.session == session, issued[page.id]?.token == save.token else { return false }
        try write(page)
        return true
    }
}
