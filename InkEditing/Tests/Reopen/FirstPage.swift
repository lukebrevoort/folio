// Synthetic catalogs, the production queue and real temporary files. No Apple gestures.
import Foundation

private typealias Row = [String: Any]
private typealias Stamp = [String: String]
private func expectFirst(_ ok: Bool, _ line: UInt = #line) {
    precondition(ok, "first-page check failed at line \(line)")
}

private struct FirstBooks: Codable {
    let original, neighbor, folder, fresh: UUID
    let prior: PageCreation?
    let originalBytes: Data
}

private struct FirstVisit: Codable {
    let page, blank, session: UUID
    let blankBytes: Data
}

extension Reopen {
    func firstPage(_ phase: String) async throws {
        let fixture = root.appendingPathComponent("fixture.json")
        let visit = root.appendingPathComponent("visit.json")
        let library = root.appendingPathComponent("folio-library")
        let receipt = library.appendingPathComponent("last-creation.plist")
        let fm = FileManager.default
        if phase.hasPrefix("seed-") {
            let kind = String(phase.dropFirst(5))
            let owner = try NotebookPages(appData: root)
            let a = try await owner.apply(.create(.notebook, title: "Field notes", parentID: nil)).itemID
            let folder = try await owner.apply(.create(.folder, title: "Studio", parentID: nil)).itemID
            let b = try await owner.apply(.create(.notebook, title: "Field notes", parentID: folder)).itemID
            let first = try await owner.reserve(in: a)
            _ = try await owner.finish(first, initialArchive: Data([11]))
            let history = try ReadingPositions(appData: root)
            var prior: PageCreation?
            if ["published", "reserved", "conflict", "missing", "multiple", "wrong-receipt"].contains(kind) {
                let original = try await owner.reserve(in: b)
                prior = original
                if !["reserved", "conflict"].contains(kind) {
                    _ = try await owner.finish(original, initialArchive: Data())
                }
                if kind == "conflict" {
                    let store = try PageStore(directory: url(b, original.pageID).deletingLastPathComponent())
                    _ = try await store.createIfMissing(id: original.pageID, ink: Data([77]))
                } else if kind == "missing" {
                    try fm.moveItem(at: url(b, original.pageID), to: root.appendingPathComponent("held"))
                } else if kind == "multiple" || kind == "wrong-receipt" {
                    let another = try await owner.reserve(in: kind == "multiple" ? b : a)
                    _ = try await owner.finish(another, initialArchive: Data())
                }
            } else if kind == "pending" {
                _ = try await owner.reserve(in: a)
            } else if kind == "orphan" {
                let store = try PageStore(directory: library.appendingPathComponent(b.uuidString))
                _ = try await store.create(ink: Data([77]))
            } else if kind == "stale" {
                try history.record(b, page: UUID(), tool: .initial)
            } else if kind == "ambiguous" {
                try await owner.apply(.create(.notebook, title: "Also empty", parentID: nil))
            }
            try history.record(a, page: first.pageID, tool: .initial)
            let data = try FirstBooks(original: a, neighbor: first.pageID, folder: folder, fresh: b, prior: prior,
                                      originalBytes: Data(contentsOf: url(a, first.pageID)))
            try JSONEncoder().encode(data).write(to: fixture)
            return
        }
        let data = try JSONDecoder().decode(FirstBooks.self, from: Data(contentsOf: fixture))
        let b = data.fresh.uuidString
        func stored(_ page: UUID) throws -> StoredPage {
            try PropertyListDecoder().decode(StoredPage.self, from: Data(contentsOf: url(data.fresh, page)))
        }
        func checkOriginal() throws {
            try expectFirst(Data(contentsOf: url(data.original, data.neighbor)) == data.originalBytes)
            expectFirst(!fm.fileExists(atPath: root.appendingPathComponent("folio-pages").path))
        }
        func bytes() throws -> [String: Data] {
            var result: [String: Data] = [:]
            for case let path as String in fm.enumerator(atPath: library.path)! {
                let file = library.appendingPathComponent(path)
                if try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                    result[path] = try Data(contentsOf: file)
                }
            }
            return result
        }
        func scope(_ row: Row) -> Stamp { row["scope"] as! Stamp }
        if phase.hasPrefix("interrupt-") {
            // Invalidate the original Library visit on a durable boundary, never a timer.
            let shelf = try await NotebookActivation(appData: root, blank: Data(), decode: { _ in })
            try await shelf.leave(visit: shelf.visit!, current: { true })
            let browse: Row = ["op": "catalog", "source": shelf.scope(grid: ""), "verb": "browse", "kind": "",
                               "title": "", "destination": data.folder.uuidString, "path": [String]()]
            _ = try await shelf.catalogCommand(browse, current: { true })
            let session = UUID(uuidString: shelf.scope(grid: "")["visit"]!)!
            let history = library.appendingPathComponent("reading-positions.plist")
            let membership = library.appendingPathComponent("folio-library.plist")
            let previous = try Data(contentsOf: history)
            let boundary = phase == "interrupt-reserved" ? receipt : membership
            let baseline = try Data(contentsOf: boundary)
            var refusedDecode = false
            do {
                _ = try await shelf.openFirstPage(data.fresh, requested: "", source: session, current: {
                    phase == "interrupt-decode" || (try? Data(contentsOf: boundary)) == baseline
                }, decode: { _ in
                    refusedDecode = true
                    throw ActivationError.unavailable
                })
                preconditionFailure("a cancelled or undecodable page was accepted")
            } catch is ActivationError {}
            expectFirst(refusedDecode == (phase == "interrupt-decode"))
            try expectFirst(Data(contentsOf: history) == previous)
            try expectFirst(Data(contentsOf: boundary) != baseline)
            expectFirst(shelf.book == nil && shelf.scope(grid: "")["visit"] != session.uuidString)
            let after = try bytes()
            do {
                _ = try await shelf.openFirstPage(data.fresh, requested: "", source: session,
                                                  current: { true }, decode: { _ in })
                preconditionFailure("a stale Library visit could start another creation")
            } catch ActivationError.stale {}
            try expectFirst(bytes() == after)
            try checkOriginal()
            print("PASS \(phase) refused before recording Continue and retired the Library visit")
            return
        }
        let initial = await request("state")
        let start = scope(initial)
        if ["cold", "verify"].contains(phase) {
            let witness = try JSONDecoder().decode(FirstVisit.self, from: Data(contentsOf: visit))
            let page = witness.page.uuidString
            expectFirst(start["book"] == b && start["page"] == page && start["visit"] != witness.session.uuidString)
            let view = try await mount(page)
            defer { view.destroy() }
            let ink = canvas(view)
            expectFirst(ink.drawing.strokes == (phase == "cold" ? [99, 33] : [99, 33, 44]))
            if phase == "cold" {
                finish(ink, [99, 33, 44])
                _ = try await settle(witness.page, failed: false)
            }
            try expectFirst(stored(witness.page).ink == Data([99, 33, 44]))
            try expectFirst(Data(contentsOf: url(data.fresh, witness.blank)) == witness.blankBytes)
            try checkOriginal()
            print("PASS first \(phase) process, original page reopened and edited, adjacent blank and same-title peer unchanged")
            return
        }
        let kind = String(phase.dropFirst(5))
        expectFirst(start["book"] == data.original.uuidString && start["page"] == data.neighbor.uuidString)
        let original = try await mount(data.neighbor.uuidString)
        await perform("library", data.neighbor.uuidString)
        original.destroy()
        let browse: Row = ["op": "catalog", "source": scope(await request("state")), "verb": "browse", "kind": "",
                           "title": "", "destination": data.folder.uuidString, "path": [String]()]
        expectFirst(await send(browse)["ok"] as? Bool == true)
        let state = await request("state")
        let source = scope(state)
        let offer = state["firstPage"] as? Row
        func command(_ page: String, op: String = "openFirstPage", id: String? = nil, from: Stamp? = nil) -> Row {
            ["op": op, "source": from ?? source, "book": id ?? b, "page": page, "revision": ""]
        }
        let prior = try bytes()
        if phase == "recover" {
            let ticket = try PropertyListDecoder().decode(PageCreation.self, from: Data(contentsOf: receipt))
            expectFirst(ticket.notebookID == data.fresh && offer?["notebookID"] as? String == b)
            let exists = fm.fileExists(atPath: url(data.fresh, ticket.pageID).path)
            let id = ticket.pageID.uuidString
            expectFirst(exists ? offer?["pageID"] as? String == id : offer?["pageID"] is NSNull)
            let answer = await send(command(exists ? id : ""))
            expectFirst(answer["ok"] as? Bool == true && (answer["selected"] as? Stamp)?["page"] == id)
            try expectFirst(Data(contentsOf: receipt) == prior[receipt.lastPathComponent])
            let pages = await request("state")["pages"] as! [Stamp]
            expectFirst(pages.map { $0["id"]! } == [id])
            try expectFirst(ReadingPositions(appData: root).page(in: data.fresh) == ticket.pageID)
            try checkOriginal()
            print("PASS fresh process recovered the one original reservation and recorded its loaded page")
            return
        }
        let expected = kind == "published" ? data.prior!.pageID.uuidString : ""
        for invalid in [command(data.neighbor.uuidString), command(expected, from: start),
                        command(expected, id: data.original.uuidString), command(expected, op: "openNotebook"),
                        command(expected.isEmpty ? UUID().uuidString : "")] {
            expectFirst(await send(invalid)["ok"] as? Bool == false)
        }
        try expectFirst(bytes() == prior)
        let authorized = command(expected)
        if !["empty", "published", "reserved"].contains(kind) {
            expectFirst(offer == nil)
            expectFirst(await send(authorized)["ok"] as? Bool == false)
            if let ticket = data.prior { expectFirst(await send(command(ticket.pageID.uuidString))["ok"] as? Bool == false) }
            try expectFirst(bytes() == prior)
            try checkOriginal()
            print("PASS first \(kind) offered no action and refused forged requests without changing catalog files")
            return
        }
        guard let offer, offer["notebookID"] as? String == b else { fatalError("no authorized first-page offer for \(kind)") }
        if expected.isEmpty { expectFirst(offer["pageID"] is NSNull) }
        else { expectFirst(offer["pageID"] as? String == expected) }
        let reply = await send(authorized)
        let ticket = try PropertyListDecoder().decode(PageCreation.self, from: Data(contentsOf: receipt))
        expectFirst(reply["ok"] as? Bool == true && ticket.notebookID == data.fresh)
        if let reserved = data.prior { expectFirst(ticket == reserved) }
        let page = ticket.pageID.uuidString
        expectFirst(reply["firstPage"] as? Stamp == ["notebookID": b, "pageID": page])
        expectFirst(await send(authorized)["ok"] as? Bool == false)
        let selected = await request("state")
        expectFirst(scope(selected)["book"] == b && scope(selected)["page"] == page)
        expectFirst((selected["pages"] as! [Stamp]).map { $0["id"]! } == [page])
        expectFirst(try ReadingPositions(appData: root).page(in: data.fresh) == ticket.pageID)
        let view = try await mount(page)
        defer { view.destroy() }
        let ink = canvas(view)
        expectFirst(ink.drawing.strokes.isEmpty)
        finish(ink, [99])
        _ = try await settle(ticket.pageID, failed: false)
        // The last-page turn captures a changed drawing before its delegate callback.
        let directory = url(data.fresh, ticket.pageID).deletingLastPathComponent()
        let disk = try bytes()
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        let mounted = await request("state")
        let session = UUID(uuidString: scope(mounted)["visit"]!)!
        let canvasID = UUID(uuidString: mounted["canvasVisit"] as! String)!
        func swipe() -> NotebookNavigation.Swipe.Token {
            module.beginPageSwipe(on: session, canvas: canvasID, at: CGPoint(x: 400, y: 500), singleDirectFinger: true)!
        }
        func end(_ token: NotebookNavigation.Swipe.Token) async -> NotebookNavigation.Reply {
            await module.releasePageSwipe(token, at: CGPoint(x: 320, y: 500), singleDirectFinger: true)
        }
        ink.drawing.strokes = [99, 33]
        let refused = swipe()
        expectFirst(await end(refused) == .refused(.save))
        _ = try await settle(ticket.pageID, failed: true)
        try expectFirst(bytes() == disk)
        expectFirst(ink.drawing.strokes == [99, 33])
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        await perform("retry", page)
        expectFirst(await end(refused) == .ignored)
        try expectFirst(stored(ticket.pageID).ink == Data([99, 33]))
        let fresh = swipe()
        guard case .selected(let blank) = await end(fresh) else { fatalError("fresh swipe failed") }
        for _ in 0..<64 { expectFirst(await end(fresh) == .ignored) }
        try view.setProps(await props(blank.uuidString))
        await perform("showPages", blank.uuidString)
        let grid = await request("state")
        let tiles = grid["previews"] as! [Row]
        expectFirst(tiles.count == 2 && tiles[0]["page"] as? String == page && tiles[1]["blank"] as? Bool == true)
        await perform("openPage", page)
        try view.setProps(await props(page))
        expectFirst(canvas(view).drawing.strokes == [99, 33])
        let stamp = scope(await request("state"))
        let witness = try FirstVisit(page: ticket.pageID, blank: blank, session: UUID(uuidString: stamp["visit"]!)!,
                                     blankBytes: Data(contentsOf: url(data.fresh, blank)))
        try JSONEncoder().encode(witness).write(to: visit)
        try checkOriginal()
        print("PASS first \(kind), exact owner and ticket, 5 refusals, save refusal, Retry, fresh turn, 64 duplicates and original thumbnail")
    }
}
