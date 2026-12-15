import Foundation

// Test-only secondary history. The notebook remains the sole authority for current ink.
@MainActor
final class History<Archive: StrokeArchive> {
    typealias Owner = EditingSession<Archive>
    typealias Frame = Owner.Frame
    struct Record: Codable, Equatable {
        let page: UUID
        let revision: UInt64
        let ink: Data
    }

    enum Capture: Equatable { case retained, unchanged, full, unavailable }
    enum Admission: Equatable { case full, invalid, requiresAtomicRestore }

    private let owner: Owner
    private let root: URL
    private(set) var frame: Frame
    private var busy = false
    private var previous: Frame?

    private init(owner: Owner, frame: Frame, root: URL) {
        self.owner = owner
        self.frame = frame
        self.root = root
    }

    static func resume(_ root: URL, blank: Data) async throws -> History {
        let (owner, frame) = try await Owner.resume(directory: root, blank: blank)
        return History(owner: owner, frame: frame, root: root)
    }

    func file(_ page: UUID) -> URL { root.appendingPathComponent(page.uuidString + ".fixture-history") }

    func records(_ page: UUID) throws -> [Record] {
        let url = file(page)
        let attrs: [FileAttributeKey: Any]
        do { attrs = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? NSNumber, size.uint64Value <= 2_097_152 else {
            throw InkEditError.refused
        }
        let records = try PropertyListDecoder().decode([Record].self, from: Data(contentsOf: url))
        guard records.count <= 32 else { throw InkEditError.refused }
        var remaining = 1_048_576
        var last: UInt64?
        for record in records {
            guard record.page == page, last.map({ $0 < record.revision }) ?? true,
                  record.ink.count <= remaining else { throw InkEditError.refused }
            _ = try InkEditor<Archive>.validated(record.ink)
            remaining -= record.ink.count
            last = record.revision
        }
        return records
    }

    private func fits(_ records: [Record], _ bytes: Data) -> Bool {
        records.count < 32 && bytes.count <= 1_048_576 - records.reduce(0) { $0 + $1.ink.count }
    }

    // Admission only. A future restore must retain the displaced head atomically.
    // Never fall through to finishStroke when admission fails.
    func requestRestore(_ record: Record, using ticket: Owner.Ticket) -> Admission {
        guard !busy, ticket == frame.ticket, !frame.page.pending, !frame.drawing,
              record.page == ticket.page, record.ink != frame.page.archive,
              let past = try? records(ticket.page), past.contains(record),
              let last = past.last, last.revision < ticket.revision else { return .invalid }
        return fits(past, frame.page.archive) ? .requiresAtomicRestore : .full
    }

    // Only a successful primary commit can trigger optional capture.
    private func capture(_ before: Frame) throws -> Capture {
        let id = before.ticket.page
        let past = try records(id)
        if let last = past.last, last.revision >= before.ticket.revision { return .unavailable }
        guard fits(past, before.page.archive) else { return .full }
        let record = Record(page: id, revision: before.ticket.revision, ink: before.page.archive)
        try PropertyListEncoder().encode(past + [record]).write(to: file(id), options: .atomic)
        return .retained
    }

    enum Event { case begin, finish(Data), retry, open(UUID) }

    func send(_ event: Event, using ticket: Owner.Ticket) async throws -> Capture {
        guard !busy, frame.ticket == ticket else { throw InkEditError.stale }
        busy = true
        defer { busy = false }
        let command: Owner.Command
        switch event {
        case .begin: command = .beginStroke
        case .open(let id): command = .open(id)
        case .finish(let bytes): command = .finishStroke(bytes)
        case .retry: command = .retry
        }
        let original = previous ?? frame
        switch await owner.send(command, using: ticket) {
        case .dropped: throw InkEditError.stale
        case .refused(let next):
            frame = next
            if next.page.pending { previous = original }
            throw InkEditError.refused
        case .accepted(let next):
            frame = next
            previous = nil
            guard next.ticket.page == original.ticket.page,
                  next.ticket.revision != original.ticket.revision else { return .unchanged }
            return (try? capture(original)) ?? .unavailable
        }
    }
}
