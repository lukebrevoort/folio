// Run the staged FolioInk queue with real temporary files. These points and
// synthetic archives exercise Swift routing, not UIKit contact recognition.
import Foundation

private struct TurnWitness: Codable {
    let blank, session: UUID
    let source, adjacent: Data
}

private func require(_ ok: Bool, _ line: UInt = #line) {
    precondition(ok, "catalog turn failed at line \(line)")
}

extension Reopen {
    func turn(_ phase: String) async throws {
        if phase == "legacy-fence" {
            let book = try InkNotebook(directory: root)
            try await book.resume(blank: Data([31]))
            let source = book.active!
            do {
                try await book.create(blank: Data(), current: { false })
                preconditionFailure("late change published the default notebook page")
            } catch InkNotebookError.unsavedInk {}
            let ids = try await book.pages.list()
            require(book.active == source && book.orderedIDs == [source] && ids.count == 2)
            let reserved = ids.first { $0 != source }!
            try await book.create(blank: Data(), current: { true })
            require(book.orderedIDs == [source, reserved] && book.active == reserved)
            try await require(book.pages.committedPage(source).ink == Data([31]))
            print("PASS default notebook rechecked the source after preparation, fresh retry used the original reservation")
            return
        }
        let pair = try JSONDecoder().decode(Pair.self, from: Data(contentsOf: root.appendingPathComponent("synthetic-ids.json")))
        let catalog = root.appendingPathComponent("folio-library")
        let receipt = catalog.appendingPathComponent("last-creation.plist")
        let membership = catalog.appendingPathComponent("folio-library.plist")
        let witness = root.appendingPathComponent("synthetic-turn.json")
        let source = url(pair.a, pair.neighbor)
        let adjacent = url(pair.a, pair.first)
        let decoder = PropertyListDecoder()

        func state() async -> [String: String] {
            await request("state")["scope"] as! [String: String]
        }
        func members() async -> [String] {
            let rows = await request("state")["pages"] as! [[String: String]]
            return rows.map { $0["id"]! }
        }
        func record(_ id: UUID) throws -> StoredPage {
            try decoder.decode(StoredPage.self, from: Data(contentsOf: url(pair.a, id)))
        }
        func checkPeers() throws {
            for (book, page) in [(pair.b, pair.other), (pair.a, pair.orphan)] {
                try require(Data(contentsOf: url(book, page)) == Data(contentsOf: root.appendingPathComponent(page.uuidString)))
            }
        }
        let current = await state()
        require(current["book"] == pair.a.uuidString)
        let view = try await mount(current["page"]!)
        defer { view.destroy() }
        let originalOrder = [pair.first.uuidString, pair.neighbor.uuidString]

        if phase == "cold" || phase == "verify" {
            let prior = try JSONDecoder().decode(TurnWitness.self, from: Data(contentsOf: witness))
            require(current["page"] == prior.blank.uuidString && current["visit"] != prior.session.uuidString)
            require(await members() == originalOrder + [prior.blank.uuidString])
            let ink = canvas(view)
            if phase == "cold" {
                require(current["revision"] == "0" && ink.drawing.strokes.isEmpty)
                finish(ink, [47])
                _ = try await settle(prior.blank, failed: false)
            } else {
                require(current["revision"] == "1" && ink.drawing.strokes == [47])
            }
            try require(record(prior.blank).ink == Data([47]))
            try require(Data(contentsOf: source) == prior.source && Data(contentsOf: adjacent) == prior.adjacent)
            try checkPeers()
            print("PASS \(phase) process, exact selected blank and edit, source, adjacent page, same-title peer and orphan")
            return
        }

        let start = CGPoint(x: 400, y: 500), left = CGPoint(x: 320, y: 500)
        let initial = await request("state")
        let oldCanvas = UUID(uuidString: initial["canvasVisit"] as! String)!
        let oldSession = UUID(uuidString: current["visit"]!)!
        typealias Token = NotebookNavigation.Swipe.Token
        func begin(_ session: UUID, _ canvas: UUID, direct: Bool = true) -> Token? {
            module.beginPageSwipe(on: session, canvas: canvas, at: start, singleDirectFinger: direct)
        }
        func release(_ token: Token, direct: Bool = true) async -> NotebookNavigation.Reply {
            await module.releasePageSwipe(token, at: left, singleDirectFinger: direct)
        }
        let originalReceipt = try Data(contentsOf: receipt)
        let originalMembership = try Data(contentsOf: membership)
        let before = try Data(contentsOf: source)
        let first = try Data(contentsOf: adjacent)
        func unchanged() throws {
            try require(Data(contentsOf: receipt) == originalReceipt && Data(contentsOf: membership) == originalMembership)
            try require(Data(contentsOf: adjacent) == first)
            try checkPeers()
        }

        require(begin(oldSession, oldCanvas, direct: false) == nil)
        if phase == "unqualified" {
            require(begin(oldSession, oldCanvas) == nil)
            require(canvas(view).isUserInteractionEnabled)
            try unchanged()
            print("PASS unqualified host refused swipe and kept ordinary input")
            return
        }
        if phase == "captured" {
            let paper = canvas(view)
            paper.zoomScale = 2
            require(begin(oldSession, oldCanvas) == nil)
            paper.zoomScale = 1
            paper.contentSize.width = paper.bounds.width + 1
            require(begin(oldSession, oldCanvas) == nil)
            paper.contentSize.width = paper.bounds.width
            paper.adjustedContentInset.right = 1
            require(begin(oldSession, oldCanvas) == nil)
            paper.adjustedContentInset.right = 0
            paper.contentOffset.x = 1
            require(begin(oldSession, oldCanvas) == nil)
            paper.contentOffset.x = 0
            paper.isDecelerating = true
            require(begin(oldSession, oldCanvas) == nil)
            paper.isDecelerating = false
            for state in [PKCanvasView.DrawingGesture.State.began, .changed, .cancelled, .ended] {
                paper.drawingGestureRecognizer.state = state
                require(begin(oldSession, oldCanvas) == nil)
                require(await request("state")["ticket"] as? String == "")
            }
            paper.drawingGestureRecognizer.state = .possible
            let transient = begin(oldSession, oldCanvas)!
            paper.isDragging = true
            view.view.layoutSubviews()
            paper.isDragging = false
            require(await release(transient) == .ignored)
            let displaced = begin(oldSession, oldCanvas)!
            paper.isZooming = true
            require(await release(displaced) == .refused(.stale))
            paper.isZooming = false
            require(await release(displaced) == .ignored)
            try unchanged()
            require(await state() == current)
            print("PASS measured fit, pan, offset, motion and drawing states refused, stale lift consumed")
        }
        let open = begin(oldSession, oldCanvas)!
        require(!canvas(view).isUserInteractionEnabled)
        require(await release(open) == .selected(pair.neighbor))
        require(await release(open) == .ignored)
        try view.setProps(await props(pair.neighbor.uuidString))
        let now = await request("state")
        let session = UUID(uuidString: (now["scope"] as! [String: String])["visit"]!)!
        let canvasID = UUID(uuidString: now["canvasVisit"] as! String)!
        require(session != oldSession && oldCanvas != canvasID)
        require(begin(oldSession, canvasID) == nil && begin(session, oldCanvas) == nil)
        let ink = canvas(view)
        require(ink.drawing.strokes == [22])
        try unchanged()
        let cancelled = begin(session, canvasID)!
        module.cancelPageSwipe(cancelled)
        require(await release(cancelled) == .ignored)
        let multiple = begin(session, canvasID)!
        require(await release(multiple, direct: false) == .ignored)
        require(ink.isUserInteractionEnabled)
        try unchanged()
        let detached = begin(session, canvasID)!
        view.view.attached = false
        view.view.didMoveToWindow()
        view.view.attached = true
        view.view.didMoveToWindow()
        require(await release(detached) == .ignored)
        try unchanged()

        if phase.hasPrefix("departure-") {
            let fields = phase.split(separator: "-")
            let op = String(fields[1]), signal = String(fields[2])
            let delegate = ink.delegate!
            if op != "library" { await perform("showPages", pair.neighbor.uuidString) }
            let target = op == "openPage" ? pair.first.uuidString : pair.neighbor.uuidString
            let reply = await request(op, target) {
                require(!ink.isUserInteractionEnabled)
                if signal != "untouched" {
                    ink.drawing.strokes = [22, 88]
                    if signal == "immediate" { delegate.canvasViewDrawingDidChange(ink) }
                }
            }
            if signal == "delayed" { delegate.canvasViewDrawingDidChange(ink) }
            let retained = await state()["page"] == pair.neighbor.uuidString
            if signal == "untouched" {
                require(reply["ok"] as? Bool == true && !retained)
                try require(Data(contentsOf: source) == before)
            } else {
                require(reply["ok"] as? Bool == false && retained)
                _ = try await settle(pair.neighbor, failed: false)
                try require(record(pair.neighbor).ink == Data([22, 88]) && record(pair.neighbor).revision == 1)
                try unchanged()
                require(await request("state")["recovery"] as? Bool == false)
                // Wait for the refresh caused by the saved edit before
                // issuing a fresh command with the new scope and grid ticket.
                if op != "library" {
                    for _ in 0..<2000 {
                        let after = await request("state")
                        if (after["previews"] as? [[String: Any]])?.count == 2 { break }
                        try await Task.sleep(nanoseconds: 1_000_000)
                    }
                }
                await perform(op, target)
                require(await state()["page"] != pair.neighbor.uuidString)
                try require(record(pair.neighbor).ink == Data([22, 88]) && record(pair.neighbor).revision == 1)
            }
            print("PASS \(op) \(signal) notification, correct departure decision and source archive")
            return
        }

        if phase == "late" {
            let token = begin(session, canvasID)!
            ink.drawing.strokes = [22, 88]
            let late = await release(token)
            require(late == .refused(.stale) || late == .ignored)
            _ = try await settle(pair.neighbor, failed: false)
            try require(record(pair.neighbor).ink == Data([22, 88]))
            try unchanged()
            require(await release(token) == .ignored)
            print("PASS late canvas change invalidated a turn, durably saved only that newer edit")
            return
        }

        if phase == "interrupted" {
            let held = root.appendingPathComponent("held-membership")
            try FileManager.default.moveItem(at: membership, to: held)
            try FileManager.default.createDirectory(at: membership, withIntermediateDirectories: false)
            let token = begin(session, canvasID)!
            let result = await release(token)
            try FileManager.default.removeItem(at: membership)
            try FileManager.default.moveItem(at: held, to: membership)
            require(result == .reconcile && !ink.isUserInteractionEnabled)
            require(await request("state")["recovery"] as? Bool == true)
            require(await members() == originalOrder)
            let pending = try decoder.decode(PageCreation.self, from: Data(contentsOf: receipt))
            require(pending.notebookID == pair.a && !originalOrder.contains(pending.pageID.uuidString))
            try require(record(pending.pageID).ink.isEmpty)
            try require(Data(contentsOf: membership) == originalMembership && Data(contentsOf: source) == before)
            require(begin(session, canvasID) == nil)
            require(await release(token) == .ignored)
            let post = try decoder.decode(PageCreation.self, from: Data(contentsOf: receipt))
            require(pending == post)
            try checkPeers()
            print("PASS interrupted publication held selection, refused repeated creation and preserved the lone reservation")
            return
        }

        // A drawing change is visible to capture before a final delegate callback.
        let directory = source.deletingLastPathComponent()
        let refuse = phase == "refusal" || phase == "held-refusal"
        if refuse {
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        }
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        ink.drawing.strokes = [22, 33]
        var token = begin(session, canvasID)!
        if refuse {
            if phase == "held-refusal" { _ = try await settle(pair.neighbor, failed: true) }
            require(await release(token) == .refused(.save))
            _ = try await settle(pair.neighbor, failed: true)
            try unchanged()
            try require(Data(contentsOf: source) == before)
            require(begin(session, canvasID) == nil)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            await perform("retry", pair.neighbor.uuidString)
            require(await release(token) == .ignored)
            require(await members() == originalOrder)
            try unchanged()
            token = begin(session, canvasID)!
        } else if phase == "held" || phase == "held-late" || phase == "held-pan" {
            // Let the writer finish the capture while this exact contact is still down.
            _ = try await settle(pair.neighbor, failed: false)
            let completed = await state()
            require(completed["visit"] == session.uuidString && completed["page"] == pair.neighbor.uuidString)
            require(completed["revision"] == "1" && completed["edit"] == "")
            try require(record(pair.neighbor).ink == Data([22, 33]))
            try unchanged()
            require(await members() == originalOrder && !ink.isUserInteractionEnabled)
            for _ in 0..<4 { view.view.layoutSubviews() }
            require(await release(cancelled) == .ignored)
            if phase == "held-late" {
                ink.drawing.strokes = [22, 33, 88]
                require(await release(token) == .refused(.stale))
                _ = try await settle(pair.neighbor, failed: false)
                try require(record(pair.neighbor).ink == Data([22, 33, 88]) && record(pair.neighbor).revision == 2)
            } else if phase == "held-pan" {
                ink.zoomScale = 2
                ink.isDragging = true
                for x in [8, 16, 24] {
                    ink.contentOffset.x = CGFloat(x)
                    view.view.layoutSubviews()
                }
                ink.contentOffset.x = 0
                ink.isDragging = false
                ink.zoomScale = 1
                require(await release(token) == .ignored)
                try require(record(pair.neighbor).ink == Data([22, 33]) && record(pair.neighbor).revision == 1)
            }
            if phase != "held" {
                require(await release(token) == .ignored && ink.isUserInteractionEnabled)
                require(await members() == originalOrder)
                try unchanged()
                print("PASS \(phase), interrupted after capture, latest ink retained, no append")
                return
            }
        } else { require(phase == "captured") }
        let reply = await release(token)
        guard case .selected(let added) = reply else { fatalError("\(phase): expected one blank on first lift, got \(reply)") }
        require(!originalOrder.contains(added.uuidString))
        for _ in 0..<64 { require(await release(token) == .ignored) }
        require(await members() == originalOrder + [added.uuidString])
        let result = await state()
        require(result["page"] == added.uuidString && result["revision"] == "0" && result["visit"] != session.uuidString)
        let published = try decoder.decode(PageCreation.self, from: Data(contentsOf: receipt))
        require(published.notebookID == pair.a && published.pageID == added)
        let saved = try record(pair.neighbor)
        require(saved.ink == Data([22, 33]) && saved.revision == 1)
        try require(record(added).ink.isEmpty && record(added).revision == 0 && Data(contentsOf: adjacent) == first)
        try checkPeers()
        try view.setProps(await props(added.uuidString))
        require(canvas(view).isUserInteractionEnabled && canvas(view).drawing.strokes.isEmpty)
        let facts = try TurnWitness(blank: added, session: UUID(uuidString: result["visit"]!)!,
                                    source: Data(contentsOf: source), adjacent: first)
        try JSONEncoder().encode(facts).write(to: witness)
        print("PASS \(phase), fitted existing-page selection, cancellation, 64 duplicate releases, one source save and one blank")
    }
}
