import Foundation

private typealias Entry = [String: Any]
private typealias Origin = [String: String]
private func requireCreation(_ good: Bool, _ line: UInt = #line) {
    precondition(good, "clean start failed at line \(line)")
}

private struct Created: Codable {
    let rootID, rootPage, folder, studio: UUID
    let mark: Data
}

extension Reopen {
    func creation(_ phase: String) async throws {
        let ids = root.appendingPathComponent("test-witness.json")
        let library = root.appendingPathComponent("folio-library")
        let receipt = library.appendingPathComponent("last-creation.plist")
        let catalog = library.appendingPathComponent("folio-library.plist")
        let positions = library.appendingPathComponent("reading-positions.plist")
        func disk() -> [Data?] { [catalog, positions, receipt].map { try? Data(contentsOf: $0) } }
        func scope(_ state: Entry) -> Origin { state["scope"] as! Origin }
        func action(_ state: Entry, _ verb: String, kind: String = "", title: String = "", to: String = "") -> Entry {
            ["op": "catalog", "source": scope(state), "verb": verb, "kind": kind, "title": title,
             "path": state["folderPath"]!, "destination": to]
        }
        func open(_ state: Entry, _ id: UUID, _ page: String = "") -> Entry {
            ["op": "openFirstPage", "source": scope(state), "book": id.uuidString, "page": page, "revision": ""]
        }
        func accepted(_ request: Entry, _ line: UInt = #line) async -> Entry {
            let reply = await send(request)
            requireCreation(reply["ok"] as? Bool == true, line)
            requireCreation((reply["selected"] as! Origin)["visit"] != (request["source"] as! Origin)["visit"], line)
            return reply
        }
        func rejected(_ request: Entry, _ line: UInt = #line) async {
            let before = disk()
            requireCreation(await send(request)["ok"] as? Bool == false, line)
            requireCreation(before == disk(), line)
        }
        func browse(_ id: String) async {
            _ = await accepted(action(await request("state"), "browse", to: id))
        }
        func begin(_ kind: String) async -> Entry {
            _ = await accepted(action(await request("state"), "begin", kind: kind))
            let form = await request("state")
            requireCreation(form["draftKind"] as? String == kind)
            return form
        }
        func create(_ form: Entry, _ name: String) async -> UUID {
            let kind = form["draftKind"] as! String
            let submission = action(form, "submit", kind: kind, title: name)
            let reply = await accepted(submission)["catalog"] as! Entry
            let id = UUID(uuidString: reply["created"] as! String)!
            let state = await request("state")
            let row = (state["items"] as! [Entry]).first { $0["id"] as? String == id.uuidString }!
            requireCreation(row["title"] as? String == name && row["kind"] as? String == kind)
            requireCreation((row["parentID"] as? String) == (form["folderPath"] as! [String]).last)
            requireCreation((row["pageIDs"] as! [String]).isEmpty)
            requireCreation(reply["offered"] as? String == (kind == "notebook" ? id.uuidString : ""))
            await rejected(submission)
            return id
        }

        if phase == "empty" {
            let initial = await request("state")
            requireCreation(initial["ready"] as? Bool == true && initial["inLibrary"] as? Bool == true)
            requireCreation((initial["items"] as? [Entry])?.isEmpty == true)
            requireCreation((initial["positions"] as? [Entry])?.isEmpty == true)
            requireCreation(initial["firstPage"] is NSNull && initial["recentID"] is NSNull)
            for file in ["folio-notebook.plist", "folio-pages", "folio-library/last-creation.plist",
                         "folio-library/reading-positions.plist"] {
                requireCreation(!FileManager.default.fileExists(atPath: root.appendingPathComponent(file).path))
            }
            let stale = await begin("notebook")
            _ = await accepted(action(stale, "cancel", kind: "notebook"))
            let first = await begin("notebook")
            await rejected(action(stale, "submit", kind: "notebook", title: "Dismissed"))
            await rejected(action(first, "submit", kind: "folder", title: "Wrong kind"))
            await rejected(action(first, "submit", kind: "notebook", title: "../escape"))
            await rejected(action(first, "browse", to: UUID().uuidString))
            let a = await create(first, "Field notes")
            let pending = await request("state")
            requireCreation(disk()[1] == nil && disk()[2] == nil)
            await rejected(action(pending, "begin", kind: "notebook"))
            await rejected(open(pending, a, "bad"))
            let firstOpen = open(pending, a)
            let reply = await accepted(firstOpen)
            let page = UUID(uuidString: (reply["selected"] as! Origin)["page"]!)!
            let view = try await mount(page.uuidString)
            await rejected(firstOpen)
            await rejected(action(await request("state"), "begin", kind: "notebook"))
            finish(canvas(view), [11])
            _ = try await settle(page, failed: false)
            await perform("library", page.uuidString)
            view.destroy()
            let rootSheet = await begin("folder")
            await rejected(action(rootSheet, "submit", kind: "folder", title: "Field notes"))
            let folder = await create(rootSheet, "Studio")
            let previous = await request("state")
            await rejected(action(previous, "browse", to: a.uuidString))
            await browse(folder.uuidString)
            await rejected(action(previous, "begin", kind: "folder"))
            let form = await begin("notebook")
            requireCreation(form["folderPath"] as? [String] == [folder.uuidString])
            for path in [[], [a.uuidString], [folder.uuidString, folder.uuidString]] {
                var invalid = action(form, "submit", kind: "notebook", title: "Wrong destination")
                invalid["path"] = path
                await rejected(invalid)
            }
            let b = await create(form, "Field notes")
            requireCreation(a != b)
            let studio = await request("state")
            requireCreation(studio["recentID"] as? String == a.uuidString)
            await browse("")
            await rejected(open(studio, b))
            await rejected(open(await request("state"), b))
            let saved = try Created(rootID: a, rootPage: page, folder: folder, studio: b,
                                    mark: Data(contentsOf: url(a, page)))
            try JSONEncoder().encode(saved).write(to: ids)
            print("PASS empty Library, cancel and stale sheet, path and duplicate refusal, two same-title covers, hidden first open refused")
            return
        }

        let books = try JSONDecoder().decode(Created.self, from: Data(contentsOf: ids))
        let b = books.studio
        let page = books.rootPage.uuidString
        if phase == "interrupt" {
            // End this process after attachment but before the position is recorded.
            let shelf = try await NotebookActivation(appData: root, blank: Data(), decode: { _ in })
            try await shelf.leave(visit: shelf.visit!, current: { true })
            let move: Entry = ["op": "catalog", "source": shelf.scope(grid: ""), "verb": "browse", "kind": "",
                               "destination": books.folder.uuidString, "path": [String](), "title": ""]
            _ = try await shelf.catalogCommand(move, current: { true })
            let old = disk()
            let session = UUID(uuidString: shelf.scope(grid: "")["visit"]!)!
            do {
                _ = try await shelf.openFirstPage(b, requested: "", source: session,
                    current: { disk()[0] == old[0] }, decode: { _ in })
                preconditionFailure("interrupted visit recorded an unacknowledged page")
            } catch ActivationError.stale {}
            requireCreation(disk()[0] != old[0] && disk()[1] == old[1] && disk()[2] != old[2])
            print("PASS interrupted Studio placement left a published page and no new position")
        } else {
            let prior = disk()
            let ticket = try PropertyListDecoder().decode(PageCreation.self, from: Data(contentsOf: receipt))
            requireCreation(ticket.notebookID == b)
            let state = await request("state")
            if phase == "verify" {
                requireCreation(scope(state)["book"] == b.uuidString && scope(state)["page"] == ticket.pageID.uuidString)
                let view = try await mount(ticket.pageID.uuidString)
                requireCreation(canvas(view).drawing.strokes == [99])
                view.destroy()
                print("PASS new process restored the second Field notes by ID with its own mark")
            } else {
                requireCreation(scope(state)["book"] == books.rootID.uuidString && scope(state)["page"] == page)
                let original = try await mount(page)
                requireCreation(canvas(original).drawing.strokes == [11])
                let mounted = await request("state")
                let session = UUID(uuidString: scope(mounted)["visit"]!)!
                let canvasID = UUID(uuidString: mounted["canvasVisit"] as! String)!
                let token = module.beginPageSwipe(on: session, canvas: canvasID, at: CGPoint(x: 400, y: 500),
                                                  singleDirectFinger: true)!
                let turn = await module.releasePageSwipe(token, at: CGPoint(x: 320, y: 500), singleDirectFinger: true)
                requireCreation(turn == .refused(.stale) && disk() == prior)
                await perform("library", page)
                original.destroy()
                await browse(books.folder.uuidString)
                let shown = await request("state")
                await rejected(open(shown, b))
                let reply = await accepted(open(shown, b, ticket.pageID.uuidString))
                requireCreation((reply["selected"] as! Origin)["page"] == ticket.pageID.uuidString)
                requireCreation(disk()[0] == prior[0] && disk()[2] == prior[2])
                let view = try await mount(ticket.pageID.uuidString)
                finish(canvas(view), [99])
                _ = try await settle(ticket.pageID, failed: false)
                view.destroy()
                print("PASS peer append refused, receipt unchanged, explicit Studio recovery reused one exact page")
            }
        }
        try requireCreation(Data(contentsOf: url(books.rootID, books.rootPage)) == books.mark)
    }
}
