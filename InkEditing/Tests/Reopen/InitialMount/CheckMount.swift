import Foundation

// Each phase owns a fresh process. Only synthetic UUIDs and stroke markers
// cross a process boundary. Never print notebook contents, paths or IDs.
@main @MainActor struct CheckMount {
    static func main() async throws {
        let phase = CommandLine.arguments[1]
        let root = URL(fileURLWithPath: CommandLine.arguments[2])
        let r = Reopen(root: root, module: FolioInkModule(context: ExactContext(data: root)))
        if phase == "seed" { try await r.catalog("seed"); return }
        if phase == "empty" {
            let host = NativeViews(r.module)
            let future = host.createNode(1)
            let initial = await r.request("state")
            expect(initial["inLibrary"] as? Bool == true, "clean storage opened a writer")
            let inLibrary = host.createNode(2)
            func action(_ verb: String) async -> State {
                let s = await r.request("state")
                return await r.send(["op": "catalog", "source": s["scope"]!, "path": s["folderPath"]!,
                                     "verb": verb, "kind": "notebook", "title": verb == "submit" ? "Demo" : "",
                                     "destination": ""])
            }
            expect(await action("begin")["ok"] as? Bool == true, "begin failed")
            let created = await action("submit")["catalog"] as! State
            let library = await r.request("state")
            let reply = await r.send(["op": "openFirstPage", "book": created["created"]!, "page": "",
                                      "source": library["scope"]!, "revision": ""])
            expect(reply["ok"] as? Bool == true, "first page failed")
            let raw = try projection(await r.request("state"), blocked: true)
            for stale in [future, inLibrary] {
                host.send(stale, raw)
                expect(host.canvas(stale) == nil, "empty shelf carried an old node into a new book")
                host.destroy(id: stale.id)
            }
            let real = host.createNode(3, raw)
            expect(host.canvas(real)?.isUserInteractionEnabled == true, "genuine first page refused")
            host.destroy(id: real.id)
            print("PASS empty")
            return
        }
        let ids = try JSONDecoder().decode(Pair.self, from: Data(contentsOf: root.appendingPathComponent("synthetic-ids.json")))
        let first = ids.first.uuidString, prior = root.appendingPathComponent("prior-projection")
        let file = r.url(ids.a, ids.first), before = try Data(contentsOf: file)
        let host = NativeViews(r.module)
        var early: NodeView?
        if phase == "early" { early = host.createNode(1) }
        if ["priorEarly", "wrongEarlyBook", "wrongEarlyPage"].contains(phase) {
            var firstProps = try fields(String(contentsOf: prior, encoding: .utf8))
            if phase == "wrongEarlyBook" { firstProps["notebookId"] = ids.b.uuidString }
            if phase == "wrongEarlyPage" { firstProps["pageId"] = ids.neighbor.uuidString }
            early = host.createNode(1, try json(firstProps))
        }
        let state = await r.request("state")
        let raw = try projection(state, blocked: true), props = try fields(raw)
        let scope = state["scope"] as! Payload
        expect(scope["book"] == ids.a.uuidString && scope["page"] == first, "wrong first page")
        expect(state["canvasMounted"] as? Bool == false, "mounted before a valid projection")
        let wrong = ["notebookId": ids.b.uuidString, "pageId": ids.neighbor.uuidString,
                     "visitId": UUID().uuidString, "inkTool": "unknown"]
        func altered(_ field: String) throws -> String {
            var changed = props
            changed[field] = wrong[field]
            return try json(changed)
        }
        func unmounted(_ node: NodeView, _ label: String) async {
            expect(host.canvas(node) == nil, label + " installed a canvas")
            expect(node.subviews.first?.isUserInteractionEnabled != true, "placeholder intercepts input")
            let s = await r.request("state")
            expect(s["canvasMounted"] as? Bool == false && s["canvasVisit"] as? String == "", label + " changed owner")
            expect(await r.request("library", first)["ok"] as? Bool == false, label + " allowed navigation")
        }
        func attached(_ node: NodeView, _ label: String) async throws -> PKCanvasView {
            let s = await r.request("state"), entry = host.entries[node.id]!
            guard entry.handle != nil, entry.state == "ready", s["canvasMounted"] as? Bool == true,
                  let ink = host.canvas(node), ink.isUserInteractionEnabled, ink.delegate != nil else {
                let reason = entry.error == "create refused: Stale writing visit." ? "stale create" : entry.state
                print("FAIL \(label) after matching props: \(reason), handle=\(entry.handle != nil), mounted=\(s["canvasMounted"]!)")
                exit(1)
            }
            expect(ink.bounds.size == node.bounds.size && node.subviews.count == 1 && node.subviews[0].isUserInteractionEnabled &&
                   node.subviews[0].subviews.count == 1, "duplicate or incorrectly sized canvas")
            expect(s["ticket"] as? String == "", "unqualified controls enabled")
            let visit = UUID(uuidString: scope["visit"]!)!, canvas = UUID(uuidString: s["canvasVisit"] as! String)!
            expect(r.module.beginPageSwipe(on: visit, canvas: canvas, at: .zero, singleDirectFinger: true) == nil,
                   "unqualified swipe enabled")
            expect(await r.request("useEraser", first)["ok"] as? Bool == false, "unqualified control allowed")
            let projected = try projection(s, blocked: false)
            host.send(node, projected)
            host.send(node, projected)
            expect(host.canvas(node) === ink && host.made == 1, "duplicate attach")
            return ink
        }

        switch phase {
        case "current":
            try Data(raw.utf8).write(to: prior)
            let node = host.createNode(1, raw, visible: false)
            expect(host.canvas(node) != nil, "valid create rejected")
            node.attached = true
            expect(await r.request("state")["canvasMounted"] as? Bool == false, "mounted with zero bounds")
            host.show(node)
            let pen = try await attached(node, phase)
            expect(pen.drawing.strokes == [11], "wrong first ink")
            for field in ["notebookId", "pageId", "visitId"] {
                host.send(node, try altered(field))
                expect(host.canvas(node) === pen && pen.isUserInteractionEnabled, "stale update replaced the canvas")
            }
            await r.perform("showPages", first)
            await r.perform("dismissPages", first)
            await r.perform("library", first)
            host.destroy(id: node.id)
            let library = await r.request("state")
            expect(library["inLibrary"] as? Bool == true, "Library did not open")
            let open = await r.send(["op": "openNotebook", "source": library["scope"]!,
                                     "book": ids.b.uuidString, "page": ids.other.uuidString, "revision": ""])
            expect(open["ok"] as? Bool == true, "peer open failed")
            let stale = host.createNode(2, raw)
            await unmounted(stale, "previous book")
            let other = try projection(await r.request("state"), blocked: true)
            host.send(stale, other)
            await unmounted(stale, "competing book")
            let peer = host.createNode(3, other)
            expect(host.canvas(peer)?.drawing.strokes == [99], "peer did not attach")
            host.destroy(id: peer.id)
        case "wrongEarlyBook", "wrongEarlyPage":
            let node = early!
            await unmounted(node, phase)
            host.send(node, raw)
            await unmounted(node, "unrelated early projection")
            host.destroy(id: node.id)
            let actual = host.createNode(2, raw)
            expect(host.canvas(actual)?.drawing.strokes == [11], "a stale node poisoned the real open")
            host.destroy(id: actual.id)
        case "late", "prior", "early", "priorEarly":
            let old = try String(contentsOf: prior, encoding: .utf8)
            expect(try fields(old)["visitId"] != props["visitId"], "stale visit control was current")
            let node = early ?? host.createNode(1, phase == "prior" ? old : nil)
            await unmounted(node, "waiting")
            for field in ["notebookId", "pageId", "visitId", "inkTool"] {
                host.send(node, try altered(field))
                await unmounted(node, field)
            }
            var noTool = props
            noTool["inkTool"] = nil
            host.send(node, try json(noTool))
            await unmounted(node, "incomplete correction")
            host.send(node, raw)
            let ink = try await attached(node, phase)
            expect(host.entries[node.id]?.error == nil, "correction left a host error")
            expect(ink.drawing.strokes == [11], "wrong recovered drawing")
            await r.perform("showPages", first)
            await r.perform("dismissPages", first)
            host.destroy(id: node.id)
        case "refused":
            var bad = [#"{"visitId":1}"#, "{", #"{"visitId":"bad"}"#]
            for f in ["notebookId", "pageId", "inkTool"] { bad.append(try altered(f)) }
            var broken = props
            broken["visitId"] = "invalid"
            bad.append(try json(broken))
            for (index, text) in bad.enumerated() {
                let node = host.createNode(UInt32(index), text)
                expect(host.entries[node.id]?.handle == nil, "unrelated create was admitted")
                host.send(node, raw)
                await unmounted(node, "terminal error")
                host.destroy(id: node.id)
            }
        case "destroy", "closed", "recovery":
            let node = host.createNode(1)
            if phase == "destroy" { host.destroy(id: node.id) }
            if phase == "closed" { r.module.destroy() }
            if phase == "recovery" {
                let shelf = Mirror(reflecting: r.module).children.first { $0.label == "shelf" }!.value as! NotebookActivation
                shelf.requireRecovery()
            }
            host.send(node, raw)
            await unmounted(node, phase)
            host.destroy(id: node.id)
        case "race":
            let slow = host.createNode(1), fast = host.createNode(2, raw)
            let pen = host.canvas(fast)!
            host.send(slow, raw)
            expect(host.canvas(slow) == nil && host.canvas(fast) === pen && pen.isUserInteractionEnabled,
                   "late node stole the winner")
            host.destroy(id: fast.id)
            host.send(slow, try json(props) + " ")
            await unmounted(slow, "winner retired")
            host.destroy(id: slow.id)
        case "retry":
            let node = host.createNode(1)
            host.send(node, raw)
            let pen = try await attached(node, phase)
            let folder = file.deletingLastPathComponent().path
            let fm = FileManager.default
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
            r.finish(pen, [11, 33])
            let dirty = try await r.settle(ids.first, failed: true)
            let edit = (dirty["scope"] as! Payload)["edit"]!
            expect(!edit.isEmpty, "failed write lost edit")
            expect(try Data(contentsOf: file) == before, "failed write changed disk")
            expect(await r.request("library", first)["ok"] as? Bool == false, "left with failed save")
            let duplicate = host.createNode(2)
            host.send(duplicate, raw)
            expect(host.canvas(duplicate) == nil && host.canvas(node) === pen && pen.drawing.strokes == [11, 33],
                   "waiting replacement stole pending ink")
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
            let reply = await r.request("retry", first)
            expect(reply["ok"] as? Bool == true && (reply["saved"] as? Payload)?["edit"] == edit,
                   "retry did not acknowledge captured edit")
            host.destroy(id: node.id)
        case "cold":
            let node = host.createNode(1, raw)
            let pen = try await attached(node, phase)
            expect(scope["revision"] == "1" && pen.drawing.strokes == [11, 33], "wrong reopened ink")
            r.finish(pen, [11, 33, 55])
            let saved = try await r.settle(ids.first, failed: false)
            expect((saved["scope"] as! Payload)["revision"] == "2", "wrong revision after edit")
            let after = try PropertyListDecoder().decode(StoredPage.self, from: Data(contentsOf: file))
            expect(after.ink == Data([11, 33, 55]), "lost reopened edit")
            host.destroy(id: node.id)
        default: fatalError("unknown test")
        }
        if !["retry", "cold"].contains(phase) {
            expect(try Data(contentsOf: file) == before, "unexpected write")
        }
        for (book, page) in [(ids.a, ids.neighbor), (ids.b, ids.other), (ids.a, ids.orphan)] {
            let old = try Data(contentsOf: root.appendingPathComponent(page.uuidString))
            expect(try Data(contentsOf: r.url(book, page)) == old, "neighbor, same-title book or orphan changed")
        }
        print("PASS \(phase)")
    }
}
