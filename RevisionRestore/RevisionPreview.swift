import Foundation

/// Scratch model only. The envelope is deliberately incompatible with live PKDrawing bytes.
final class RevisionPreview {
    struct Entry: Codable, Equatable {
        let revision: UInt64
        let ink: Data
    }

    struct Preview {
        let source: Entry
        let current: Entry
        fileprivate let session: UUID
        fileprivate let base: StoredPage
    }

    enum Failure: Error { case corrupt, stale, unavailable }

    private struct Timeline: Codable {
        let page: UUID
        let past: [Entry]
        let ink: Data
    }

    private struct Envelope: Codable {
        let payload: Data
        let checksum: UInt64
    }

    private let store: PageStore
    private let session = UUID()
    private let valid: (Data) -> Bool

    init(scratch: URL, valid: @escaping (Data) -> Bool) throws {
        store = try PageStore(directory: scratch)
        self.valid = valid
    }

    // FNV-1a detects accidental payload damage. No authenticity guarantee.
    private static func checksum(_ data: Data) -> UInt64 {
        data.reduce(14695981039346656037) { ($0 ^ UInt64($1)) &* 1099511628211 }
    }

    private func encode(_ timeline: Timeline) throws -> Data {
        let encoder = PropertyListEncoder()
        let payload = try encoder.encode(timeline)
        return try encoder.encode(Envelope(payload: payload, checksum: Self.checksum(payload)))
    }

    private func decode(_ page: StoredPage) throws -> Timeline {
        let decoder = PropertyListDecoder()
        let envelope = try decoder.decode(Envelope.self, from: page.ink)
        guard Self.checksum(envelope.payload) == envelope.checksum else { throw Failure.corrupt }
        let timeline = try decoder.decode(Timeline.self, from: envelope.payload)
        guard timeline.page == page.id, valid(timeline.ink) else { throw Failure.corrupt }
        var upper = page.revision
        for prior in timeline.past.reversed() {
            guard prior.revision < upper, valid(prior.ink) else { throw Failure.corrupt }
            upper = prior.revision
        }
        return timeline
    }

    // Fixture setup only. Never seed on open.
    func seed(_ id: UUID, first: Data, second: Data) async throws {
        guard first != second, valid(first), valid(second) else { throw Failure.corrupt }
        try await seed(id, first, second, on: store)
    }

    private func seed(_ id: UUID, _ first: Data, _ second: Data, on writer: isolated PageStore) throws {
        guard !(try writer.pageIDs()).contains(id) else { throw Failure.stale }
        let initial = try writer.createIfMissing(id: id, ink: encode(Timeline(page: id, past: [], ink: first)))
        _ = try append(second, to: initial, on: writer)
    }

    func preview(page id: UUID, revision: UInt64) async throws -> Preview {
        let page = try await store.load(id)
        let timeline = try decode(page)
        guard let source = timeline.past.first(where: { $0.revision == revision }) else {
            throw Failure.unavailable
        }
        return Preview(source: source, current: Entry(revision: page.revision, ink: timeline.ink),
                       session: session, base: page)
    }

    func restore(_ preview: Preview, on id: UUID) async throws -> Entry {
        guard preview.session == session, preview.base.id == id else { throw Failure.stale }
        return try await append(preview.source.ink, to: preview.base, on: store)
    }

    // One actor turn from comparison through atomic replacement. Never predict a ticket number.
    private func append(_ bytes: Data, to base: StoredPage, on writer: isolated PageStore) throws -> Entry {
        let page = try writer.load(base.id)
        guard page.revision == base.revision, page.ink == base.ink else { throw Failure.stale }
        let timeline = try decode(page)
        guard valid(bytes), bytes != timeline.ink else { throw Failure.unavailable }
        let prior = Entry(revision: page.revision, ink: timeline.ink)
        let next = Timeline(page: page.id, past: timeline.past + [prior], ink: bytes)
        let save = try writer.prepare(page: page.id, ink: encode(next))
        guard try writer.commit(save) else { throw Failure.stale }
        return Entry(revision: save.revision, ink: bytes)
    }
}
