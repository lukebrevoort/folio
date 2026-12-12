
// Compile in the same file as InkPages in the preview bundle only.
#if FOLIO_EDIT_REPLAY
extension InkPages {
    // The coordinator excludes other commands throughout both suspensions.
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
