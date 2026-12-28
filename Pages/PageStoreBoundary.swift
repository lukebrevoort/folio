import Foundation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

/// Disposable synthetic store only. All bytes, copy reservations, order and
/// tombstones live in one atomically replaced file. No production index access.
@MainActor
final class PageStoreBoundary {
    struct Record: Codable, Equatable {
        let id: UUID
        let ink, paper: Data
    }

    struct Seed {
        let book, active: UUID
        let pages: [Record]
    }

    enum Fault { case none, afterReservation, beforeCommit, afterCommit }
    enum Failure: Error { case locked, invalid, interrupted }

    private struct Trash: Codable {
        let generation: UUID
        let original, remaining: [UUID]
    }

    private struct Reservation: Codable {
        let source, target: UUID
    }

    private struct Manifest: Codable {
        let format: Int
        let book, active, first: UUID
        var revision: UInt64
        var order: [UUID]
        var records: [Record]
        var trash: Trash?
        var reserved: [Reservation]

        func validate() throws {
            let ids = Set(records.map(\.id))
            let live = Set(order)
            guard format == 1, ids.count == records.count, live.count == order.count,
                  order.first == first, live.contains(active), live.isSubset(of: ids)
            else { throw Failure.invalid }
            if let trash {
                guard reserved.isEmpty, trash.remaining == order,
                      trash.original.first == first, trash.original.count == ids.count,
                      Set(trash.original) == ids, live.count < ids.count,
                      trash.original.filter(live.contains) == order else { throw Failure.invalid }
            } else {
                guard live == ids else { throw Failure.invalid }
            }
            let targets = Set(reserved.map(\.target))
            guard targets.count == reserved.count, targets.isDisjoint(with: ids),
                  Set(reserved.map(\.source)).count == reserved.count,
                  reserved.allSatisfy({ live.contains($0.source) }) else { throw Failure.invalid }
        }

        func write(to url: URL) throws {
            try validate()
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(self).write(to: url, options: .atomic)
        }
    }

    private let file: URL
    private let descriptor: Int32
    private var manifest: Manifest
    private var visit = UUID()
    private var fenced = false

    init(directory: URL, seed: Seed? = nil) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.appendingPathComponent(".selection-lock").path,
                      O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure.locked }
        let url = directory.appendingPathComponent("synthetic-pages.plist")
        do {
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.locked }
            var loaded: Manifest
            if let seed {
                guard !FileManager.default.fileExists(atPath: url.path),
                      let first = seed.pages.first?.id else { throw Failure.invalid }
                loaded = Manifest(format: 1, book: seed.book, active: seed.active, first: first,
                                  revision: 0, order: seed.pages.map(\.id), records: seed.pages,
                                  trash: nil, reserved: [])
                try loaded.write(to: url)
            } else {
                loaded = try PropertyListDecoder().decode(Manifest.self, from: Data(contentsOf: url))
                try loaded.validate()
                // No copy becomes visible before the final manifest replacement.
                if !loaded.reserved.isEmpty {
                    loaded.reserved = []
                    try loaded.write(to: url)
                }
            }
            manifest = loaded
            file = url
            descriptor = fd
        } catch {
            close(fd)
            throw error
        }
    }

    deinit { close(descriptor) }

    /// The synthetic revision identifies a manifest, not a PencilKit edit.
    var current: NotebookRoutes.Page? {
        guard !fenced else { return nil }
        return .init(book: manifest.book, pageID: manifest.active, session: visit,
                     order: manifest.order, revision: manifest.revision)
    }

    var trashGeneration: UUID? { fenced ? nil : manifest.trash?.generation }

    func record(_ id: UUID) -> Record? {
        guard !fenced, manifest.order.contains(id) else { return nil }
        return manifest.records.first { $0.id == id }
    }

    func apply(_ draft: PageSelection, action: PageSelection.Action, fault: Fault = .none) throws -> Bool {
        guard let plan = draft.finish(action, current: current.map(NotebookRoutes.Location.page),
                                      fixedPages: false, admitted: manifest.trash == nil),
              manifest.revision < UInt64.max else { return false }
        var next = manifest
        next.order = plan.order
        if !plan.removals.isEmpty {
            guard let original = plan.restoredOrder(in: next.book, remaining: next.order) else { return false }
            next.trash = Trash(generation: UUID(), original: original, remaining: next.order)
        }
        if !plan.copies.isEmpty {
            var reservation = manifest
            reservation.reserved = plan.copies.map { Reservation(source: $0.source, target: $0.target) }
            let sources = Dictionary(uniqueKeysWithValues: manifest.records.map { ($0.id, $0) })
            for copy in reservation.reserved {
                guard let source = sources[copy.source], sources[copy.target] == nil else { return false }
                next.records.append(Record(id: copy.target, ink: source.ink, paper: source.paper))
            }
            fenced = true
            try reservation.write(to: file)
            if fault == .afterReservation { throw Failure.interrupted }
        }
        return try commit(next, fault: fault)
    }

    func restore(_ generation: UUID, from page: NotebookRoutes.Page, fault: Fault = .none) throws -> Bool {
        guard !Task.isCancelled, current == page, let trash = manifest.trash,
              trash.generation == generation, manifest.order == trash.remaining,
              manifest.revision < UInt64.max else { return false }
        var next = manifest
        next.order = trash.original
        next.trash = nil
        return try commit(next, fault: fault)
    }

    private func commit(_ proposal: Manifest, fault: Fault) throws -> Bool {
        fenced = true
        var next = proposal
        next.revision += 1
        guard !Task.isCancelled, fault != .beforeCommit else { throw Failure.interrupted }
        try next.write(to: file)
        if fault == .afterCommit { throw Failure.interrupted }
        manifest = next
        visit = UUID()
        fenced = false
        return true
    }
}
