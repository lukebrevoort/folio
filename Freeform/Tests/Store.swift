import Foundation

func checkStore(_ root: URL, _ camera: FreeformViewport, _ updated: FreeformViewport) async throws {
    let board = camera.board
    let other = FreeformViewport(board: UUID(), size: camera.size)!
    let url = root.appendingPathComponent(board.uuidString + ".camera")
    let second = root.appendingPathComponent(other.board.uuidString + ".camera")
    let pending = url.appendingPathExtension("pending")
    let unrelated = second.appendingPathExtension("pending")
    func reopen() throws -> CameraStore {
        try CameraStore.reopen(in: root, board: board, size: camera.size)
    }
    func verify(_ expected: FreeformViewport) throws {
        let first = try Data(contentsOf: url)
        let untouched = try Data(contentsOf: second)
        precondition(first == expected.record && untouched == other.record)
    }
    let a = try CameraStore.create(in: root, camera: camera)
    let b = try CameraStore.create(in: root, camera: other)
    let ticket = await a.snapshot!.ticket
    do {
        _ = try reopen()
        preconditionFailure("duplicate open")
    } catch CameraStore.Failure.busy {}
    do {
        _ = try await a.commit(other, ticket: ticket)
        preconditionFailure("wrong destination")
    } catch CameraStore.Failure.stale {}
    try verify(camera)

    // An actual exclusive staging failure leaves both records and the original ticket intact.
    try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: false)
    do {
        _ = try await a.commit(updated, ticket: ticket)
        preconditionFailure("stage was blocked")
    } catch let error as POSIXError where error.code == .EEXIST {}
    try FileManager.default.removeItem(at: pending)
    await a.inject(.beforeRename)
    do {
        _ = try await a.commit(updated, ticket: ticket)
        preconditionFailure("injected staging failure")
    } catch is CocoaError {}
    let retained = await a.snapshot
    precondition(retained?.ticket == ticket && retained?.camera == camera)
    precondition(!FileManager.default.fileExists(atPath: pending.path))
    try verify(camera)
    await a.inject(nil)
    let next = try await a.commit(updated, ticket: ticket)
    do {
        _ = try await a.commit(camera, ticket: ticket)
        preconditionFailure("duplicate")
    } catch CameraStore.Failure.stale {}
    try verify(updated)
    await a.retire()
    await b.retire()
    // Model a stopped process leaving one reserved temporary name for each board.
    try Data([1]).write(to: pending)
    try Data([2]).write(to: unrelated)
    let again = try reopen()
    let leftover = try Data(contentsOf: unrelated)
    precondition(!FileManager.default.fileExists(atPath: pending.path) && leftover == Data([2]))
    for owner in [a, again] {
        do {
            _ = try await owner.commit(camera, ticket: next.ticket)
            preconditionFailure("old owner or generation")
        } catch CameraStore.Failure.stale {}
    }
    try verify(updated)
    let live = await again.snapshot!
    await again.inject(.afterRename)
    do {
        _ = try await again.commit(camera, ticket: live.ticket)
        preconditionFailure("ambiguous replacement")
    } catch CameraStore.Failure.reopenRequired {}
    let uncertain = await again.snapshot
    precondition(uncertain == nil)
    try verify(camera)
    let recovered = try reopen()
    let actual = await recovered.snapshot!
    precondition(actual.camera == camera && actual.ticket != live.ticket)
    do {
        _ = try await again.commit(updated, ticket: live.ticket)
        preconditionFailure("uncertain ticket survived")
    } catch CameraStore.Failure.stale {}
    _ = try await recovered.commit(updated, ticket: actual.ticket)
    await recovered.retire()
    try verify(updated)
    do {
        _ = try CameraStore.create(in: root, camera: camera)
        preconditionFailure("created over existing record")
    } catch CameraStore.Failure.exists {}

    for invalid in [other.record, Data([255]), Data(repeating: 1, count: 8192)] {
        try invalid.write(to: url, options: .atomic)
        do {
            _ = try reopen()
            preconditionFailure("opened invalid record")
        } catch CameraStore.Failure.invalid {}
        let untouched = try Data(contentsOf: url)
        precondition(untouched == invalid)
    }
    try updated.record.write(to: url, options: .atomic)
    let displaced = try reopen()
    let prior = await displaced.snapshot!
    try camera.record.write(to: url, options: .atomic)
    do {
        _ = try await displaced.commit(updated, ticket: prior.ticket)
        preconditionFailure("replaced changed disk bytes")
    } catch CameraStore.Failure.reopenRequired {}
    try verify(camera)
    let final = try reopen()
    _ = try await final.commit(updated, ticket: final.snapshot!.ticket)
    await final.retire()
    try verify(updated)
    print("PASS owner lock, board identity, failed stage, retry, bounded cleanup, stale writer, uncertain replacement and disk recovery")
}

// First process exits immediately after syncing the pending file. A fresh process
// must reacquire the board, remove only that pending file and open the old record.
func interruptedWriter(_ root: URL, stop: Bool) async throws {
    let id = UUID(uuidString: "FE29C807-87D3-4F71-8B43-7FBA56144719")!
    let size = CGSize(width: 300, height: 600)
    let start = FreeformViewport(board: id, size: size)!
    let next = FreeformViewport(board: id, size: size, scale: 2)!
    if stop {
        let store = try CameraStore.create(in: root, camera: start)
        await store.inject(.stopAfterStage)
        _ = try await store.commit(next, ticket: store.snapshot!.ticket)
        preconditionFailure("expected abrupt exit")
    }
    let temp = root.appendingPathComponent(id.uuidString + ".camera.pending")
    let orphan = try Data(contentsOf: temp)
    precondition(orphan == next.record)
    let store = try CameraStore.reopen(in: root, board: id, size: size)
    let recovered = await store.snapshot!
    precondition(recovered.camera == start && !FileManager.default.fileExists(atPath: temp.path))
    await store.retire()
    print("PASS abrupt process exit, lock reacquisition, pending cleanup and previous record")
}
