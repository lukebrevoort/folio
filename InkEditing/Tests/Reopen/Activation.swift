// Production module and real temporary stores. Synthetic stroke identities only.
import Foundation

struct Pair: Codable {
    let a, first, neighbor, folder, b, other, orphan: UUID
}

private typealias Object = [String: Any]
private typealias Scope = [String: String]

extension Reopen {
    func url(_ book: UUID, _ page: UUID) -> URL {
        root.appendingPathComponent("folio-library/\(book.uuidString)/\(page.uuidString).folio-page")
    }

    private func seed(many: Bool = false) async throws -> Pair {
        let catalog = try NotebookPages(appData: root)
        let a = try await catalog.apply(.create(.notebook, title: "Field notes", parentID: nil)).itemID
        let folder = try await catalog.apply(.create(.folder, title: "Studio", parentID: nil)).itemID
        let b = try await catalog.apply(.create(.notebook, title: "Field notes", parentID: folder)).itemID
        func attach(_ id: UUID, _ stroke: UInt8) async throws -> UUID {
            let ticket = try await catalog.reserve(in: id)
            _ = try await catalog.finish(ticket, initialArchive: Data([stroke]))
            return ticket.pageID
        }
        let first = try await attach(a, 11)
        let neighbor = try await attach(a, 22)
        if many {
            for _ in 2..<50 { _ = try await attach(a, 253) }
        }
        let other = try await attach(b, 99)
        let store = try PageStore(directory: url(a, first).deletingLastPathComponent())
        let orphan = try await store.create(ink: Data([77])).id
        let history = try ReadingPositions(appData: root)
        try history.record(b, page: other, tool: .initial)
        try history.record(a, page: first, tool: .initial)
        for (book, page) in [(a, neighbor), (b, other), (a, orphan)] {
            try Data(contentsOf: url(book, page)).write(to: root.appendingPathComponent(page.uuidString))
        }
        precondition(a != b && Set([first, neighbor, other, orphan]).count == 4)
        return Pair(a: a, first: first, neighbor: neighbor, folder: folder, b: b, other: other, orphan: orphan)
    }

    private func checkNeighbors(_ ids: Pair) throws {
        for (book, page) in [(ids.a, ids.neighbor), (ids.b, ids.other), (ids.a, ids.orphan)] {
            let expected = try Data(contentsOf: root.appendingPathComponent(page.uuidString))
            let observed = try Data(contentsOf: url(book, page))
            precondition(expected == observed, "neighbor, other book or unlisted archive changed")
        }
        for name in ["folio-pages", "folio-notebook.plist"] {
            precondition(!FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path))
        }
    }

    func settle(_ id: UUID, failed: Bool) async throws -> [String: Any] {
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        for _ in 0..<2000 {
            let state = await request("state")
            precondition(state["active"] as? String == id.uuidString)
            if state["failed"] as? Bool == failed && state["dirty"] as? Bool == failed { return state }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        fatalError("save did not settle")
    }

    private func collision(_ phase: String, _ pair: Pair) async throws {
        let directory = root.appendingPathComponent("folio-pages")
        let index = root.appendingPathComponent("folio-notebook.plist")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let original = phase == "unlisted" ? pair.orphan : pair.first
        var id = original
        if phase == "reservation" {
            let catalog = try NotebookPages(appData: root)
            id = try await catalog.reserve(in: pair.a).pageID
        }
        let catalogBytes = try Data(contentsOf: url(pair.a, original))
        let receipt = root.appendingPathComponent("folio-library/last-creation.plist")
        let owner = try Data(contentsOf: receipt)
        switch phase {
        case "empty", "existing", "unlisted":
            try catalogBytes.write(to: directory.appendingPathComponent(id.uuidString + ".folio-page"))
        case "order", "active", "pendingCreation", "reservation":
            var values = try PropertyListSerialization.propertyList(from: Data(contentsOf: index),
                                                                  format: nil) as! Object
            if phase == "order" { values["order"] = (values["order"] as! [String]) + [id.uuidString] }
            else { values[phase == "reservation" ? "pendingCreation" : phase] = id.uuidString }
            try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0).write(to: index)
        default: fatalError("unknown collision case")
        }
        let before = try? Data(contentsOf: index)
        let history = root.appendingPathComponent("folio-library/reading-positions.plist")
        let oldPositions = try Data(contentsOf: history)
        do {
            _ = try await NotebookActivation(appData: root, blank: Data(), decode: { _ in })
            fatalError("accepted catalog UUID in legacy \(phase)")
        } catch ActivationError.stale {}
        let after = try? Data(contentsOf: index)
        let positions = try Data(contentsOf: history)
        let archived = try Data(contentsOf: url(pair.a, original))
        let finalOwner = try Data(contentsOf: receipt)
        precondition(before == after && oldPositions == positions && catalogBytes == archived && owner == finalOwner,
                     "wrote before rejecting legacy \(phase) collision")
        print("PASS \(phase) catalog UUID conflict refused before legacy import, positions or archive write")
    }

    func catalog(_ phase: String) async throws {
        let receipt = root.appendingPathComponent("synthetic-ids.json")
        if phase == "seed" || phase == "seed-many" {
            let pair = try await seed(many: phase == "seed-many")
            try JSONEncoder().encode(pair).write(to: receipt)
            print("PASS same title in two folders, two UUIDs, three published pages and one unlisted archive")
            return
        }
        let ids = try JSONDecoder().decode(Pair.self, from: Data(contentsOf: receipt))
        let (a, first, b, other) = (ids.a, ids.first, ids.b, ids.other)
        if phase == "duplicate" {
            let url = root.appendingPathComponent("folio-library/reading-positions.plist")
            var values = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as! Object
            let entries = values["entries"] as! [Any]
            values["entries"] = entries + entries
            let duplicate = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
            try duplicate.write(to: url)
            do {
                _ = try await NotebookActivation(appData: root, blank: Data(), decode: { _ in })
                fatalError("duplicate reading positions were silently combined")
            } catch ActivationError.stale {}
            let after = try Data(contentsOf: url)
            precondition(duplicate == after)
            print("PASS ambiguous reading positions refused without rewriting history")
            return
        }
        if phase.hasPrefix("collision-") {
            try await collision(String(phase.dropFirst(10)), ids)
            return
        }
        if phase == "legacy" {
            let legacy = try InkNotebook(directory: root)
            try await legacy.resume(blank: Data([65]))
            return
        }
        if phase == "alias" {
            let linked = root.appendingPathComponent("alias", isDirectory: true)
            try FileManager.default.createDirectory(at: linked, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: linked.appendingPathComponent("folio-pages"),
                                                       withDestinationURL: url(a, first).deletingLastPathComponent())
            do {
                _ = try await NotebookActivation(appData: linked, blank: Data(), decode: { _ in })
                fatalError("catalog directory accepted by legacy importer")
            } catch PageCreationError.unsafePath {}
            precondition(!FileManager.default.fileExists(atPath: linked.appendingPathComponent("folio-notebook.plist").path))
            print("PASS linked catalog directory refused before legacy import")
            return
        }
        func scope(_ state: Object) -> Scope { state["scope"] as! Scope }
        func pages(_ state: Object) -> [Scope] { state["pages"] as! [Scope] }
        func command(_ op: String, _ from: Object, _ book: UUID, _ page: UUID, _ revision: String = "") -> Object {
            ["op": op, "source": scope(from), "book": book.uuidString, "page": page.uuidString, "revision": revision]
        }
        func refuse(_ command: Object) async {
            let reply = await send(command)
            precondition(reply["ok"] as? Bool == false, "accepted stale or blocked request")
        }
        var trace: [String: Object] = [:]
        func accept(_ command: Object) async -> Object {
            let reply = await send(command)
            let after = await request("state")
            precondition(reply["ok"] as? Bool == true && reply["selected"] as? Scope == scope(after),
                         "wrong receipt for \(command["op"]!) \(reply)")
            if command["op"] as? String == "retry" {
                let original = command["source"] as! Scope
                let saved = reply["saved"] as! Scope
                precondition(saved["edit"] == original["edit"] && saved["edit"] == reply["captured"] as? String
                             && saved["from"] == original["revision"] && saved["revision"] == scope(after)["revision"])
                trace["retryReceipt"] = reply
            }
            let echoed = reply["request"] as! Object
            precondition(NSDictionary(dictionary: echoed).isEqual(to: command))
            return after
        }
        func record(_ suffix: String, _ state: Object) { trace[suffix] = state }
        let initial = await request("state")
        precondition(scope(initial)["book"] == a.uuidString && scope(initial)["page"] == first.uuidString)
        let mounted = try await mount(first.uuidString)
        if phase == "mixed" || phase == "mixed-cold" {
            defer { mounted.destroy() }
            let shelf = await accept(command("library", initial, a, first))
            let rows = shelf["items"] as! [Object]
            let legacy = (rows.first { $0["title"] as? String == "My notebook" })!
            let legacyID = legacy["id"] as! String
            let file = root.appendingPathComponent("legacy-uuid")
            if phase == "mixed" { try Data(legacyID.utf8).write(to: file) }
            let savedID = try String(contentsOf: file, encoding: .utf8)
            precondition(legacyID == savedID && legacyID != a.uuidString && legacyID != b.uuidString)
            precondition(shelf["recentID"] as? String == a.uuidString)
            print("PASS durable separate legacy ID without replacing the recent catalog selection")
            return
        }
        let ink = canvas(mounted)
        try checkNeighbors(ids)
        if phase == "many" {
            let order = pages(initial).map { $0["id"]! }
            precondition(order.count == 50)
            var visited: [String] = []
            var live = await accept(command("showPages", initial, a, first))
            let old = command("openPage", live, a, first, "0")
            var windows = 0
            while true {
                let images = live["previews"] as! [Object]
                precondition(live["previewStart"] as? Int == visited.count && !images.isEmpty)
                let bytes = images.reduce(0) { $0 + ($1["image"] as! String).utf8.count }
                precondition(bytes <= 2 * 1024 * 1024 && images.count <= PageThumbnails.capacity)
                for image in images {
                    precondition(image["revision"] as? String == "0" && image["image"] as! String != "")
                    visited.append(image["page"] as! String)
                }
                windows += 1
                if visited.count == order.count { break }
                let next = command("laterPages", live, a, first)
                live = await accept(next)
                await refuse(next)
            }
            precondition(visited == order)
            await refuse(old)
            await refuse(command("openPage", live, a, first, "0"))
            live = await request("state")
            let earlier = await accept(command("earlierPages", live, a, first))
            let last = await accept(command("laterPages", earlier, a, first))
            let target = UUID(uuidString: order.last!)!
            let selected = await accept(command("openPage", last, a, target, "0"))
            try mounted.setProps(await props(target.uuidString))
            precondition(canvas(mounted).drawing.strokes == [253])
            let reopened = await accept(command("showPages", selected, a, target))
            precondition(reopened["previewStart"] as? Int == last["previewStart"] as? Int)
            try checkNeighbors(ids)
            print("PASS 50 committed pages over \(windows) bounded windows, stale or invisible taps refused, page 50 reachable")
            return
        }
        if phase == "attachment" {
            let presented = await accept(command("showPages", initial, a, first))
            var live = presented
            let before = try Data(contentsOf: url(a, first))
            for op in ["openPage", "newPage"] {
                for restored in [false, true] {
                    let old = command(op, live, a, op == "openPage" ? ids.neighbor : first, op == "openPage" ? "0" : "")
                    func attach(_ value: Bool) {
                        mounted.view.attached = value
                        mounted.view.didMoveToWindow()
                    }
                    let reply = await send(old) {
                        attach(false)
                        if restored { attach(true) }
                    }
                    let detached = await request("state")
                    precondition(reply["ok"] as? Bool == false && pages(detached).count == 2 &&
                                 scope(detached)["page"] == first.uuidString && scope(detached)["grid"] != scope(live)["grid"],
                                 "accepted stale \(op) after attachment loss, returned = \(restored)")
                    if !restored {
                        await refuse(command("newPage", detached, a, first))
                        await refuse(command("openPage", detached, a, ids.neighbor, "0"))
                        attach(true)
                    }
                    await refuse(old)
                    live = await request("state")
                    precondition(live["canvasMounted"] as? Bool == true && scope(live)["grid"] != "")
                }
            }
            let lateAdd = command("newPage", live, a, first)
            let late = await send(lateAdd) { ink.delegate!.canvasViewDidEndUsingTool(ink) }
            precondition(late["ok"] as? Bool == false)
            await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
            await refuse(lateAdd)
            live = await request("state")
            let fresh = await accept(command("openPage", live, a, ids.neighbor, "0"))
            try mounted.setProps(await props(ids.neighbor.uuidString))
            precondition(scope(fresh)["page"] == ids.neighbor.uuidString && canvas(mounted).drawing.strokes == [22])
            let back = await accept(command("showPages", fresh, a, ids.neighbor))
            let folder = root.appendingPathComponent("folio-library")
            let receipt = folder.appendingPathComponent("last-creation.plist")
            let previous = try Data(contentsOf: receipt)
            let oldAdd = command("newPage", back, a, ids.neighbor)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
            await refuse(oldAdd)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            await refuse(oldAdd)
            let retry = await request("state")
            let still = try Data(contentsOf: receipt)
            precondition(scope(retry)["grid"] != scope(back)["grid"] && pages(retry).count == 2 && still == previous)
            let added = await accept(command("newPage", retry, a, ids.neighbor))
            print("PASS late contact and failed reservation invalidated Add, original receipt preserved until a fresh action")
            precondition(pages(added).count == 3 && scope(added)["revision"] == "0")
            let after = try Data(contentsOf: url(a, first))
            precondition(before == after)
            try checkNeighbors(ids)
            print("PASS window loss and transient reattach rejected old taps and adds, fresh selection and one new page succeeded")
            return
        }
        if phase != "switch" {
            let expected: [UInt8] = phase == "cold" ? [11, 33] : [11, 33, 44]
            precondition(ink.drawing.strokes == expected && pages(initial).count == 3)
            precondition(scope(initial)["revision"] == (phase == "cold" ? "1" : "2"))
            let previous = try String(contentsOf: root.appendingPathComponent("visit"), encoding: .utf8)
            precondition(previous != scope(initial)["visit"])
            if phase == "cold" {
                finish(ink, expected + [44])
                let after = try await settle(first, failed: false)
                precondition(scope(after)["revision"] == "2")
            }
            try checkNeighbors(ids)
            print("PASS \(phase) new process, same first page, ink \(expected), independent visit and unchanged neighbors")
            return
        }

        precondition(pages(initial).map { $0["id"]! } == [first, ids.neighbor].map(\.uuidString))
        precondition(ink.drawing.strokes == [11] && ink.isUserInteractionEnabled)
        let stale = command("newPage", initial, a, first)
        let directory = url(a, first).deletingLastPathComponent().path
        let before = try Data(contentsOf: url(a, first))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory) }
        finish(ink, [11, 33])
        let dirty = try await settle(first, failed: true)
        record("refusal", dirty)
        precondition(scope(dirty)["edit"] != "" && scope(dirty)["revision"] == "0")
        await refuse(command("library", dirty, a, first))
        await refuse(command("newPage", dirty, a, first))
        let retry = command("retry", dirty, a, first)
        await refuse(retry)
        let unchanged = try Data(contentsOf: url(a, first))
        precondition(before == unchanged && ink.drawing.strokes == [11, 33])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        for field in ["book", "page", "visit", "edit", "revision"] {
            var wrong = scope(dirty)
            wrong[field] = field == "revision" ? "1" : UUID().uuidString
            var forged = retry
            forged["source"] = wrong
            await refuse(forged)
        }
        let saved = await accept(retry)
        record("saved", saved)
        precondition(scope(saved)["edit"] == "" && scope(saved)["revision"] == "1")
        await refuse(retry)
        await refuse(stale)
        await refuse(command("newPage", saved, a, first))
        let adding = await accept(command("showPages", saved, a, first))
        record("adding", adding)
        let markers = adding["previews"] as! [Object]
        precondition(markers.count == 2 && markers.allSatisfy { $0["book"] as? String == a.uuidString })
        precondition(markers[0]["revision"] as? String == "1" && markers[1]["revision"] as? String == "0")
        precondition(markers[0]["image"] as? String != markers[1]["image"] as? String)
        let add = command("newPage", adding, a, first)
        var duplicate: Bool?
        let published = await send(add) {
            module.later(add, reply: ExactReply { duplicate = $0["ok"] as? Bool })
        }
        let added = await request("state")
        precondition(duplicate == false && published["ok"] as? Bool == true &&
                     published["selected"] as? Scope == scope(added))
        await refuse(add)
        let third = UUID(uuidString: scope(added)["page"]!)!
        let blank = try PropertyListDecoder().decode(StoredPage.self, from: Data(contentsOf: url(a, third)))
        precondition(blank.ink.isEmpty && blank.revision == 0 && pages(added).count == 3)
        try mounted.setProps(await props(third.uuidString))
        record("added", await request("state"))
        print("PASS real write refusal, wrong book/page/visit/edit/revision, fresh save and exactly one page")
        let shown = await accept(command("showPages", added, a, third))
        let previews = shown["previews"] as! [Object]
        precondition(previews.count == 3 && previews[2]["blank"] as? Bool == true && previews[2]["image"] as? String == "")
        precondition(previews[0]["image"] as? String == markers[0]["image"] as? String)
        let unreadable = url(a, first)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
        let previousTap = command("openPage", shown, a, first, "1")
        await refuse(previousTap)
        let unavailable = await request("state")
        let missing = (unavailable["previews"] as! [Object])[0]
        precondition(missing["image"] as? String == "" && missing["blank"] as? Bool == false
                     && missing["revision"] as? String == "" && scope(unavailable)["page"] == third.uuidString)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path)
        await refuse(previousTap)
        await refuse(command("openPage", unavailable, a, first, "1"))
        let refreshedImages = await request("state")
        precondition((refreshedImages["previews"] as! [Object])[0]["image"] as? String == markers[0]["image"] as? String)
        print("PASS cached target with unreadable file refused, preview never became blank, fresh image and ticket restored")
        let oldTap = command("openPage", refreshedImages, a, first, "1")
        await refuse(command("openPage", refreshedImages, a, first, "0"))
        let refreshed = await request("state")
        precondition(scope(refreshedImages)["grid"] != scope(refreshed)["grid"], "stale grid was reused")
        await refuse(oldTap)
        await refuse(command("openPage", refreshed, a, other, "0"))
        let freshGrid = await request("state")
        precondition(scope(freshGrid)["grid"] != scope(refreshed)["grid"])
        record("grid", freshGrid)
        let tap = command("openPage", freshGrid, a, first, "1")
        let selected = await accept(tap)
        await refuse(tap)
        try mounted.setProps(await props(first.uuidString))
        record("selected", await request("state"))
        let old = canvas(mounted), late = old.delegate!
        precondition(old.drawing.strokes == [11, 33] && scope(selected)["visit"] != scope(initial)["visit"])
        let shelf = await accept(command("library", selected, a, first))
        record("library", shelf)
        let items = shelf["items"] as! [Object]
        let titles = items.filter { $0["title"] as? String == "Field notes" }
        precondition(titles.count == 2 && shelf["recentID"] as? String == a.uuidString)
        await refuse(command("openNotebook", shelf, b, first))
        await refuse(command("openNotebook", shelf, a, ids.neighbor))
        await refuse(command("openNotebook", shelf, a, ids.orphan))
        let openB = command("openNotebook", shelf, b, other)
        let second = await accept(openB)
        let secondView = try await mount(other.uuidString)
        record("second", await request("state"))
        precondition(canvas(secondView).drawing.strokes == [99])
        old.drawing.strokes = [88]
        late.canvasViewDrawingDidChange(old)
        mounted.destroy()
        let again = await accept(command("library", second, b, other))
        record("again", again)
        precondition(again["recentID"] as? String == b.uuidString)
        await refuse(openB)
        let returned = await accept(command("openNotebook", again, a, first))
        let fresh = try await mount(first.uuidString)
        record("returned", await request("state"))
        secondView.destroy()
        precondition(canvas(fresh).drawing.strokes == [11, 33])
        await refuse(command("newPage", selected, a, first))
        try fresh.setProps(["notebookId": a.uuidString, "pageId": first.uuidString, "visitId": scope(selected)["visit"]!])
        precondition(canvas(fresh).isUserInteractionEnabled)
        let addGrid = await accept(command("showPages", returned, a, first))
        let interrupted = await send(command("newPage", addGrid, a, first)) { fresh.destroy() }
        let afterDetach = await request("state")
        precondition(interrupted["ok"] as? Bool == false && pages(afterDetach).count == 3)
        await refuse(command("newPage", addGrid, a, first))
        print("PASS concurrent duplicate, queued and post-detach creation refused")
        try Data(scope(returned)["visit"]!.utf8).write(to: root.appendingPathComponent("visit"))
        try checkNeighbors(ids)
        print("PASS A → Library → B → Library → A, stale grid, foreign pair, retired edit and old visit refused")
        if let path = ProcessInfo.processInfo.environment["FOLIO_SYNTHETIC_TRACE"] {
            try JSONSerialization.data(withJSONObject: trace, options: [.sortedKeys]).write(to: URL(fileURLWithPath: path))
        }
    }
}
