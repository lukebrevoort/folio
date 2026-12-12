#if FOLIO_EDIT_REPLAY
import Foundation

private typealias Session = EditingSession<Fixture>

@MainActor
private func seed(_ root: URL, _ bytes: Data) async throws -> (UUID, UUID) {
    let book = try InkNotebook(directory: root)
    try await book.resume(blank: bytes)
    let a = book.active!
    try await book.create(blank: Fixture.write([]))
    let b = book.active!
    try book.select(a)
    return (a, b)
}

@MainActor
func sessionChecks(_ root: URL) async throws {
    let blue = Mark(style: "blue", x: 5, y: 6)
    let green = Mark(style: "green", x: 50, y: 50)
    let original = try Fixture.write([blue])
    let latest = try Fixture.write([blue, green])
    let (a,b) = try await seed(root, original)
    let directory = root.appendingPathComponent("folio-pages")
    let file = directory.appendingPathComponent(a.uuidString + ".folio-page")
    let fm = FileManager.default
    let (owner, first) = try await Session.resume(directory: root, blank: Fixture.write([]))
    do {
        _ = try InkNotebook(directory: root)
        fatalError("competing writer")
    } catch PageStoreError.alreadyOpen {}
    var frame = first
    func send(_ command: Session.Command, refused: Bool = false) async {
        switch await owner.send(command, using: frame.ticket) {
        case .accepted(let next) where !refused: frame = next
        case .refused(let next) where refused: frame = next
        default: fatalError("unexpected command result")
        }
    }
    func stale(_ ticket: Session.Ticket) async {
        guard case .dropped = await owner.send(.tool(.eraseStrokes), using: ticket) else {
            fatalError("stale erase admitted")
        }
    }
    let pristine = try Data(contentsOf: file)
    // Same page ID and revision in another notebook must not grant access.
    let otherRoot = root.appendingPathComponent("synthetic-copy")
    try fm.createDirectory(at: otherRoot, withIntermediateDirectories: true)
    for name in ["folio-pages", "folio-notebook.plist"] {
        try fm.copyItem(at: root.appendingPathComponent(name), to: otherRoot.appendingPathComponent(name))
    }
    let (foreign, clone) = try await Session.resume(directory: otherRoot, blank: original)
    check(clone.ticket.page == a && clone.ticket.revision == 0, "clone mismatch")
    await stale(clone.ticket)
    guard case .dropped = await foreign.send(.beginStroke, using: first.ticket) else {
        fatalError("foreign callback")
    }
    await send(.beginStroke)
    let pencil = frame.ticket
    await send(.open(b), refused: true)
    await send(.tool(box), refused: true)
    check(frame.drawing && frame.ticket == pencil, "transition orphaned Pencil callback")
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
    do {
        defer { try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        await send(.finishStroke(latest), refused: true)
        await stale(pencil)
        await send(.open(b), refused: true)
        await send(.tool(.undo), refused: true)
        check(frame.page.pending && frame.page.archive == latest && frame.ticket.page == a, "lost draft")
        check(try Data(contentsOf: file) == pristine, "wrote over original")
    }
    let conflict = Data([0, 1])
    try conflict.write(to: file, options: .atomic)
    await send(.retry, refused: true)
    check(try Data(contentsOf: file) == conflict && frame.page.pending, "retry clobbered disk")
    try pristine.write(to: file, options: .atomic)
    await send(.retry)
    check(!frame.page.pending && frame.page.revision == 1, "retry issued twice")
    await send(.retry, refused: true)
    print("PASS exclusive writer, live Pencil refusal, pending stroke failure and same-ticket retry")

    await send(.tool(box))
    let cancelled = frame.ticket
    await send(.tool(.cancel))
    await stale(cancelled)
    await send(.tool(box))
    let beforeCopy = frame.ticket
    await send(.tool(.copy))
    await stale(beforeCopy)
    check(frame.selected == [0], "copy selection")
    let race = frame.ticket
    async let one = owner.send(.tool(.move(shift)), using: race)
    async let two = owner.send(.tool(.eraseStrokes), using: race)
    switch await (one,two) {
    case (.accepted(let winner), .dropped), (.dropped, .accepted(let winner)): frame = winner
    default: fatalError("expected exactly one winning edit")
    }
    check(frame.page.revision == 2, "double commit")
    await send(.tool(.undo))
    check(frame.page.archive == latest && frame.page.canRedo, "shared history")
    await send(.tool(.undo))
    check(frame.page.archive == original && !frame.page.canUndo, "stroke history")
    await send(.tool(.redo))
    check(frame.page.archive == latest && frame.page.canRedo, "redo lost")
    print("PASS same-revision replay dropped, concurrent move/erase single winner, unified stroke history")

    let other = Editor.Action.select([CGPoint(x: 40,y: 40), CGPoint(x: 60,y: 40),
                                      CGPoint(x: 60,y: 60), CGPoint(x: 40,y: 60)])
    let saved = try Data(contentsOf: file)
    await send(.tool(other))
    try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
    do {
        defer { try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        await send(.tool(.cut), refused: true)
        await send(.tool(.undo), refused: true)
        check(frame.page.archive == latest && frame.page.canRedo && frame.page.canUndo &&
              !frame.page.pending && frame.page.revision == 5, "rollback")
        check(try Data(contentsOf: file) == saved, "disk rollback")
    }
    let oldA = frame.ticket
    await send(.open(UUID()), refused: true)
    let target = directory.appendingPathComponent(b.uuidString + ".folio-page")
    let oldTarget = try Data(contentsOf: target)
    try conflict.write(to: target, options: .atomic)
    await send(.open(b), refused: true)
    check(try Data(contentsOf: target) == conflict && frame.ticket.page == a, "corrupt target")
    try oldTarget.write(to: target, options: .atomic)
    print("PASS foreign same-page session, cancel replay, corrupt retry base and corrupt target refused")
    await send(.open(b))
    await stale(oldA)
    await send(.tool(.paste(.zero)))
    check(frame.page.archive == original && frame.page.revision == 1, "failed cut leaked green")
    await send(.open(a))
    await stale(oldA)
    check(frame.page.archive == latest && frame.page.canRedo, "A/B isolation")
    print("PASS failed cut and undo restore disk, clipboard and history across A/B/A")

    await send(.tool(box))
    await send(.tool(.move(shift)))
    check(frame.page.revision == 8 && !frame.page.canRedo, "failed ticket gaps")
    await send(.tool(other))
    await send(.tool(.cut))
    await send(.tool(.paste(.zero)))
    check(try Fixture.read(frame.page.archive).last == green, "cut paste")
    await send(.tool(other))
    await send(.tool(.eraseStrokes))
    check(try Fixture.read(frame.page.archive).count == 1, "erase")
    let oldMount = frame.ticket
    await send(.remount)
    await stale(oldMount)
    await send(.tool(.paste(.zero)))
    check(frame.page.revision == 11, "remount clipboard")
    let disk = try PropertyListDecoder().decode(StoredPage.self, from: Data(contentsOf: file))
    check(disk.ink == frame.page.archive && disk.revision == 11, "disk divergence")
    print("PASS move, cut, paste, stroke erase, remount invalidation and private clipboard reset")
}
#endif
