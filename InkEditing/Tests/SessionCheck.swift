#if FOLIO_EDIT_REPLAY
import Foundation

private typealias Session = EditingSession<Fixture>

// Keep the envelope, page ID and revision valid while replacing only the payload.
private func replacingInk(in bytes: Data, with ink: Data) throws -> Data {
    var record = try PropertyListSerialization.propertyList(from: bytes, format: nil) as! [String: Any]
    record["ink"] = ink
    return try PropertyListSerialization.data(fromPropertyList: record, format: .binary, options: 0)
}

@MainActor
private func deniedRead(_ root: URL) async throws {
    let original = try Fixture.write([])
    let latest = try Data([32]) + Fixture.write([Mark(style: "blue", x: 5, y: 6)])
    let (a, b) = try await seed(root, original)
    let file = root.appendingPathComponent("folio-pages/" + a.uuidString + ".folio-page")
    let before = try Data(contentsOf: file)
    let (owner, first) = try await Session.resume(directory: root, blank: original)
    guard case .accepted(let started) = await owner.send(.beginStroke, using: first.ticket),
          case .refused(let invalid) = await owner.send(.finishStroke(Data([0])), using: started.ticket),
          invalid.drawing, !invalid.page.pending, invalid.page.archive == original,
          case .dropped = await owner.send(.finishStroke(latest), using: started.ticket)
    else { fatalError("invalid or stale completion") }

    let fm = FileManager.default
    let pending: Session.Frame
    try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    do {
        defer { try! fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        check((try? Data(contentsOf: file)) == nil, "fixture still readable")
        guard case .refused(let saved) = await owner.send(.finishStroke(latest), using: invalid.ticket),
              !saved.drawing, saved.page.pending, saved.page.archive == latest,
              saved.ticket.page == a, saved.ticket.revision == 0,
              case .dropped = await owner.send(.finishStroke(original), using: invalid.ticket),
              case .refused(let blocked) = await owner.send(.open(b), using: saved.ticket)
        else { fatalError("completed stroke lost on denied read") }
        pending = blocked
    }
    check(try Data(contentsOf: file) == before, "mutated unreadable page")
    let conflict = try replacingInk(in: before, with: Data([32]) + original)
    try conflict.write(to: file, options: .atomic)
    guard case .refused(let held) = await owner.send(.retry, using: pending.ticket),
          held.page.pending, held.page.archive == latest, held.ticket.page == a
    else { fatalError("divergent base accepted") }
    check(try Data(contentsOf: file) == conflict, "overwrote same-revision change")
    try before.write(to: file, options: .atomic)
    guard case .accepted(let done) = await owner.send(.retry, using: held.ticket),
          !done.page.pending, done.page.archive == latest, done.ticket.revision == 1,
          case .dropped = await owner.send(.retry, using: held.ticket),
          case .refused(let settled) = await owner.send(.retry, using: done.ticket)
    else { fatalError("stroke retry") }
    let disk = try PropertyListDecoder().decode(StoredPage.self, from: Data(contentsOf: file))
    check(disk.id == a && disk.revision == 1 && disk.ink == latest, "retry changed ink")
    guard case .accepted(let undo) = await owner.send(.tool(.undo), using: settled.ticket),
          undo.page.archive == original, !undo.page.canUndo else { fatalError("duplicate history") }
    print("PASS denied read retains valid stroke, refuses divergent base and retries exactly once")
}

@MainActor
private func repairedPage(_ root: URL) async throws {
    let blank = try Fixture.write([])
    let (a, b) = try await seed(root, blank)
    let file = root.appendingPathComponent("folio-pages/" + b.uuidString + ".folio-page")
    let good = try Data(contentsOf: file)
    let bad = try replacingInk(in: good, with: Data([0]))
    try bad.write(to: file, options: .atomic)
    let (owner, first) = try await Session.resume(directory: root, blank: blank)
    guard case .refused(let held) = await owner.send(.open(b), using: first.ticket),
          held.ticket.page == a, held.page.archive == blank
    else { fatalError("malformed ink accepted") }
    check(try Data(contentsOf: file) == bad, "malformed page overwritten")
    try good.write(to: file, options: .atomic)
    guard case .accepted(let opened) = await owner.send(.open(b), using: held.ticket),
          opened.ticket.page == b, opened.ticket.revision == 0, opened.page.archive == blank,
          case .dropped = await owner.send(.open(a), using: held.ticket)
    else { fatalError("repaired page still refused") }
    check(try Data(contentsOf: file) == good, "repair rewritten")
    print("PASS malformed ink refused then repaired page opens unchanged in same session")
}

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
private func multiStrokeReopen(_ root: URL) async throws {
    let blue = Mark(style: "blue", x: 5, y: 6)
    let green = Mark(style: "green", x: 50, y: 50)
    let red = Mark(style: "red", x: 15, y: 16)
    let blank = try Fixture.write([])
    let (a, b) = try await seed(root, Fixture.write([blue, green, red]))
    let moved = try Fixture.write([Mark(style: "blue", x: 35, y: 10), green,
                                   Mark(style: "red", x: 45, y: 20)])
    let pasted = try Fixture.write([blue, red])
    let erased = try Fixture.write([red])

    // Keep the writer and all callbacks inside this scope so resume must reload from disk.
    func edit() async throws -> Session.Ticket {
        let (owner, first) = try await Session.resume(directory: root, blank: blank)
        var frame = first
        func send(_ command: Session.Command) async {
            guard case .accepted(let next) = await owner.send(command, using: frame.ticket)
            else { fatalError("unexpected refusal: \(command)") }
            frame = next
        }
        await send(.tool(box))
        check(frame.selected == [0, 2], "lasso selected the intervening stroke")
        let stale = frame.ticket
        await send(.tool(.copy))
        guard case .dropped = await owner.send(.tool(.move(shift)), using: stale)
        else { fatalError("same-revision move replayed after copy") }
        await send(.tool(.move(shift)))
        check(frame.page.archive == moved && frame.page.revision == 1, "multi-stroke move")
        await send(.tool(.select([CGPoint(x: 30, y: 5), CGPoint(x: 48, y: 5),
                                  CGPoint(x: 48, y: 25), CGPoint(x: 30, y: 25)])))
        check(frame.selected == [0, 2], "missing moved selection before page switch")
        let source = frame.ticket
        await send(.open(b))
        check(frame.selected.isEmpty && !frame.page.canUndo, "source state leaked to destination")
        await send(.tool(.paste(.zero)))
        check(frame.page.archive == pasted && frame.page.revision == 1, "private copy order or position")
        await send(.tool(.select([.zero, CGPoint(x: 10, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 0, y: 10)])))
        guard case .dropped = await owner.send(.tool(.eraseStrokes), using: source)
        else { fatalError("source ticket erased on destination") }
        await send(.tool(.eraseStrokes))
        check(frame.page.archive == erased && frame.page.revision == 2, "destination erase")
        await send(.tool(.undo))
        check(frame.page.archive == pasted && frame.page.revision == 3, "undo destination erase")
        await send(.tool(.redo))
        check(frame.page.archive == erased && frame.page.revision == 4, "redo destination erase")
        return frame.ticket
    }

    let retired = try await edit()
    let (owner, active) = try await Session.resume(directory: root, blank: blank)
    check(active.ticket.page == b && active.page.revision == 4 && active.page.archive == erased,
          "wrong active page or destination ink after reopen")
    guard case .dropped = await owner.send(.tool(.paste(.zero)), using: retired),
          case .accepted(let clean) = await owner.send(.tool(.paste(.zero)), using: active.ticket),
          clean.page.archive == erased, clean.page.revision == 4, !clean.page.canUndo,
          case .accepted(let source) = await owner.send(.open(a), using: clean.ticket),
          source.ticket.page == a, source.page.revision == 1, source.page.archive == moved
    else { fatalError("retired session state leaked or source ink changed after reopen") }
    print("PASS multi-stroke move, private paste, isolated erase history and fresh session reopen")
}

@MainActor
private func replacementCallbacks(_ root: URL) async throws {
    let original = try Fixture.write([Mark(style: "blue", x: 5, y: 6)])
    let delayed = try Fixture.write([Mark(style: "yellow", x: 12, y: 13)])
    let outside = Mark(style: "green", x: 50, y: 50)
    // A noncanonical archive distinguishes exact undo from re-encoding the same marks.
    let replacement = try Data([32]) + Fixture.write([outside, Mark(style: "red", x: 9, y: 8)])
    let (a, b) = try await seed(root, original)
    func bytes(_ id: UUID) throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("folio-pages/" + id.uuidString + ".folio-page"))
    }
    let before = try bytes(a)
    let neighbor = try bytes(b)
    let (owner, first) = try await Session.resume(directory: root, blank: Fixture.write([]))
    var frame = first
    func send(_ command: Session.Command) async {
        guard case .accepted(let next) = await owner.send(command, using: frame.ticket)
        else { fatalError("replacement command failed: \(command)") }
        frame = next
    }
    func replay(_ command: Session.Command, using old: Session.Ticket) async {
        for _ in 0..<16 {
            guard case .dropped = await owner.send(command, using: old)
            else { fatalError("late replacement callback admitted: \(command)") }
        }
    }
    func saved(_ ink: Data, revision: UInt64) throws {
        let disk = try PropertyListDecoder().decode(StoredPage.self, from: bytes(a))
        check(disk.id == a && disk.revision == revision && disk.ink == ink, "wrong saved replacement")
        check(frame.page.archive == ink && !frame.page.pending, "wrong visible replacement")
        check(try bytes(b) == neighbor, "replacement touched B")
    }

    await send(.beginStroke)
    let abandoned = frame.ticket
    await send(.abandonStroke)
    await send(.open(b))
    check(frame.ticket.page == b, "did not visit B")
    await send(.open(a))
    await send(.tool(box))
    check(frame.selected == [0], "missing original selection")
    let selected = frame.ticket
    await send(.beginStroke)
    check(frame.drawing && frame.selected.isEmpty, "drawing inherited a selection")
    check(frame.ticket.page == a && frame.ticket.revision == abandoned.revision, "expected same revision")
    await replay(.finishStroke(delayed), using: abandoned)
    check(try bytes(a) == before, "late finish changed A")
    await send(.finishStroke(replacement))
    try saved(replacement, revision: 1)

    await send(.tool(box))
    check(frame.selected == [1], "replacement selection did not move")
    await replay(.tool(.eraseStrokes), using: selected)
    try saved(replacement, revision: 1)
    await send(.tool(.eraseStrokes))
    try saved(Fixture.write([outside]), revision: 2)
    await send(.tool(.undo))
    try saved(replacement, revision: 3)
    print("PASS delayed finish after A/B/A, stale erase on replacement, exact undo and neighbor isolation")
}

@MainActor
func sessionChecks(_ root: URL) async throws {
    try await replacementCallbacks(root.appendingPathComponent("replacement"))
    try await multiStrokeReopen(root.appendingPathComponent("multi-stroke"))
    try await deniedRead(root.appendingPathComponent("denied"))
    try await repairedPage(root.appendingPathComponent("repaired"))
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
