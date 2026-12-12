
// Compile in the same file as InkPages in the preview bundle only.
#if FOLIO_EDIT_REPLAY
extension InkPages {
    // Keep existing history on revisits. Publish a new cache entry only after
    // validating the actual payload from the same load as its envelope.
    func openValidated(_ id: UUID, validate: (Data) throws -> Void) async throws {
        if let cached = pages[id] {
            try await verify(id, against: cached.snapshot)
            try validate(cached.archive)
        } else {
            let stored = try await store.load(id)
            try validate(stored.ink)
            pages[id] = Page(stored)
        }
    }

    func verify(_ id: UUID, against snapshot: Snapshot) async throws {
        let disk = try await store.load(id)
        guard disk.revision == snapshot.revision, disk.ink == snapshot.archive else {
            throw InkEditError.stale
        }
    }

    func commitTool(on id: UUID, stage: () -> Edit?) async throws {
        guard let original = pages[id], original.pending == nil else { throw InkEditError.refused }
        guard let edit = stage() else { return }
        do {
            guard try await persist(edit) else { throw InkEditError.stale }
        } catch {
            // Never roll back a newer stroke, even if the exclusivity contract is broken.
            if pages[id]?.pending?.edit == edit { pages[id] = original }
            throw error
        }
    }
}
#endif
