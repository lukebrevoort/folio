#if os(iOS)
import Foundation
import PencilKit
import UIKit

final class FolioInkModule: ExactModule {
    override class var views: [String: ExactNativeFactory] {
        ["folio-ink": ExactNativeFactory(for: FolioInkModule.self) { module, props, events in
            try FolioInk(module: module, props: props, events: events)
        }]
    }

    @MainActor private var shelf: NotebookActivation?
    @MainActor private var tail: Task<Void, Never>?
    @MainActor private var savingPage: UUID?
    @MainActor private var closed = false
    @MainActor private var locked = false
    @MainActor private weak var surface: InkSurface?
    @MainActor private var generation = UUID()
    @MainActor private var navigation: NotebookNavigation?
    @MainActor private var finger: NotebookNavigation.Swipe.Token?
    @MainActor private var thumbnails = PageThumbnails()
    @MainActor private var controlID = UUID()
    @MainActor private var eraserOwner: WritingVisit?
    @MainActor fileprivate var erasing: Bool { visit != nil && visit == eraserOwner }
    @MainActor fileprivate var pen: PenSettings { shelf?.book?.tool ?? .initial }
    @MainActor private var acknowledged: NotebookNavigation.Edit?

    @MainActor private var grid: String { navigation?.grid?.id.uuidString ?? "" }
    @MainActor fileprivate var visit: WritingVisit? { shelf?.visit }

    @MainActor
    private func endGrid() {
        finger = nil
        navigation?.detach()
        navigation = nil
        thumbnails = PageThumbnails()
    }

    @MainActor
    fileprivate func detach(_ surface: InkSurface) {
        guard self.surface === surface else { return }
        generation = UUID()
        endGrid()
        self.surface = nil
        canvasChanged()
    }

    @MainActor
    fileprivate func selected(_ owner: WritingVisit) -> InkPages.Snapshot? {
        guard visit == owner else { return nil }
        return shelf?.book?.pages.snapshot(for: owner.page)
    }

    @MainActor
    fileprivate func acceptsInk(on owner: WritingVisit) -> Bool {
        !closed && !locked && navigation == nil && shelf?.needsRecovery == false && selected(owner) != nil
    }

    @MainActor private var vacant: Bool {
        !closed && !locked && surface == nil && navigation == nil && finger == nil && savingPage == nil
            && shelf?.needsRecovery != true && shelf?.book?.pages.pendingPageIDs.isEmpty != false
    }

    // A missing aggregate may wait for the first writer. A previous
    // session's aggregate can wait only for the same notebook and page.
    fileprivate struct FirstProjection {
        let generation: UUID
        let expected: WritingVisit?
        let prior: WritingVisit?

        func permits(_ current: WritingVisit) -> Bool {
            if let expected, expected != current { return false }
            if let prior, prior.book != current.book || prior.page != current.page { return false }
            return true
        }
    }

    @MainActor
    private func waitingFor(_ props: [String: String]) -> FirstProjection? {
        guard vacant, shelf == nil || visit != nil else { return nil }
        if props.isEmpty { return FirstProjection(generation: generation, expected: visit, prior: nil) }
        guard let book = UUID(uuidString: props["notebookId"] ?? ""),
              let page = UUID(uuidString: props["pageId"] ?? ""),
              let session = UUID(uuidString: props["visitId"] ?? ""),
              ["pen", "eraser"].contains(props["inkTool"] ?? "") else { return nil }
        let prior = WritingVisit(book: book, page: page, session: session)
        guard prior.matches(props), prior != visit else { return nil }
        let pending = FirstProjection(generation: generation, expected: visit, prior: prior)
        if let visit, !pending.permits(visit) { return nil }
        return pending
    }

    @MainActor
    fileprivate func mount(_ next: InkSurface, props: [String: String]) throws {
        if let pending = next.awaitingProjection {
            guard vacant, pending.generation == generation, let visit, pending.permits(visit),
                  acceptsInk(on: visit), ["pen", "eraser"].contains(props["inkTool"] ?? "") else {
                throw ExactNativeRefusal("Stale writing visit.")
            }
        } else if visit?.matches(props) != true, let pending = waitingFor(props) {
            // A refused Exact create has no handle to receive later props.
            // Keep an inert handle only. Folio still has no mounted canvas.
            next.awaitingProjection = pending
            next.isUserInteractionEnabled = false
            return
        }
        // Validate before taking a final drawing from a live canvas.
        guard !closed, visit?.matches(props) == true else { throw ExactNativeRefusal("Stale writing visit.") }
        try next.setProps(props)
        if next.awaitingProjection != nil {
            next.awaitingProjection = nil
            next.isUserInteractionEnabled = true
        }
        if let final = surface?.capture() {
            next.replaceDrawing(final.drawing, owner: final.owner)
        }
        generation = UUID()
        if surface != nil { endGrid() }
        surface?.retire()
        surface = next
        next.updateInput()
        canvasChanged()
    }

    @MainActor
    private func enqueue(_ operation: @escaping @MainActor (Result<NotebookActivation, Error>) async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            do {
                if shelf == nil {
                    // A pre-load view cannot carry over to a future Library open.
                    defer { if visit == nil { generation = UUID() } }
                    shelf = try await NotebookActivation(appData: context.data, blank: PKDrawing().dataRepresentation(),
                                                        decode: { _ = try decodeDrawing($0) })
                }
                if let shelf { await operation(.success(shelf)) }
            } catch { await operation(.failure(error)) }
        }
    }

    @MainActor
    private func state(_ shelf: NotebookActivation) -> [String: Any] {
        var value = shelf.state(grid: grid, revisions: thumbnails.revisions, saving: savingPage != nil,
                                mounted: surface?.canvasMounted == true, strokes: surface?.visibleStrokeCount ?? 0)
        value["previews"] = thumbnails.rows
        value["previewStart"] = thumbnails.start
        value["ticket"] = !locked && controlsReady ? controlID.uuidString : ""
        value["canvasVisit"] = surface?.ownsVisit == true ? surface?.canvasVisit.uuidString ?? "" : ""
        value["erasing"] = erasing
        value["rtl"] = surface?.effectiveUserInterfaceLayoutDirection == .rightToLeft
        return value
    }

    // Contact order and late PencilKit cancellation have not been qualified.
    // Apple builds have no switch, launch argument or prop to enable controls.
    @MainActor private var contactsQualified: Bool {
        #if os(Linux)
        context.syntheticContacts
        #else
        false
        #endif
    }

    @MainActor private var controlsReady: Bool {
        guard contactsQualified, !closed, let shelf, let book = shelf.book, let visit,
              book.active == visit.page, book.orderedIDs.contains(visit.page), !shelf.needsRecovery,
              navigation == nil, savingPage == nil, book.pages.pendingPageIDs.isEmpty,
              let surface, surface.canvasMounted, surface.allowsTransition, surface.drawingIdle else { return false }
        return true
    }

    @MainActor private func acceptsControl(_ request: [String: Any]) -> Bool {
        guard let op = request["op"] as? String else { return false }
        guard ["undo", "redo", "saveTool", "usePen", "useEraser"].contains(op) else {
            return request["ticket"] == nil
        }
        guard controlsReady, request["ticket"] as? String == controlID.uuidString,
              let visit, let page = selected(visit) else { return false }
        switch op {
        case "undo": return page.canUndo
        case "redo": return page.canRedo
        default: return true
        }
    }

    override func later(_ request: [String: Any], reply: ExactReply) {
        MainActor.assumeIsolated {
            if request["op"] as? String == "state" {
                if let shelf { reply.send(state(shelf)) }
                else {
                    enqueue { [self] result in
                        do { reply.send(state(try result.get())) }
                        catch { reply.fail("Folio couldn’t open its local notebook.") }
                    }
                }
                return
            }
            guard !closed, !locked, finger == nil, let shelf, !shelf.needsRecovery || request["op"] as? String == "retry",
                  let source = request["source"] as? [String: String], source == shelf.scope(grid: grid),
                  visit == nil || surface?.canvasMounted == true,
                  surface?.allowsTransition != false, acceptsControl(request) else {
                reply.send(["ok": false, "error": "Finish the current change and try again."])
                return
            }
            let issued = generation
            surface?.capture()
            locked = true
            surface?.updateInput()
            enqueue { [self] _ in
                defer {
                    controlID = UUID()
                    locked = false
                    surface?.updateInput()
                    changed()
                }
                do {
                    // A disabled canvas can already contain newer ink while its
                    // delegate notification is still waiting. Capture before
                    // dequeue and again at the last boundary that owns the page.
                    let leaving = ["newPage", "openPage", "library"].contains(request["op"] as? String ?? "")
                    let valid = { [self] in
                        !closed && generation == issued && shelf.scope(grid: grid) == source
                            && (visit == nil || surface?.canvasMounted == true)
                            && surface?.allowsTransition != false && acceptsControl(request)
                    }
                    guard valid(), !captureLateChange() else { throw ActivationError.stale }
                    var first: PageCreation?
                    let saved: NotebookNavigation.Edit?
                    var placement: [String: Any]?
                    if request["op"] as? String == "catalog" {
                        do { placement = try await shelf.catalogCommand(request, current: valid) }
                        catch LibraryError.duplicateTitle { throw WritingRefusal("That name is taken here. Choose another name.") }
                        catch LibraryError.invalidTitle { throw WritingRefusal("Use a name without slashes or line breaks.") }
                        saved = nil
                    } else {
                        saved = try await perform(request, shelf: shelf, first: &first, current: { [self] in
                            valid() && (!leaving || !self.captureLateChange())
                        })
                    }
                    if saved != nil, captureLateChange() { throw ActivationError.stale }
                    guard !closed, issued == generation else {
                        if request["op"] as? String == "newPage" { throw ActivationError.recovery }
                        throw ActivationError.stale
                    }
                    var response: [String: Any] = ["ok": true, "error": "", "request": request,
                                                  "selected": shelf.scope(grid: grid)]
                    if let placement { response["catalog"] = placement }
                    if let first {
                        guard let visit, first.notebookID == visit.book, first.pageID == visit.page,
                              selected(visit)?.pending == false else { throw ActivationError.recovery }
                        response["firstPage"] = ["notebookID": first.notebookID.uuidString,
                                                 "pageID": first.pageID.uuidString]
                    }
                    if let saved {
                        guard let book = shelf.book, let visit, saved.session == visit.session,
                              saved.pageID == visit.page, book.orderedIDs.contains(visit.page),
                              book.pages.pendingPageIDs.isEmpty, acknowledged == saved,
                              let revision = book.pages.savedRevision(for: saved.original),
                              let start = source["revision"].flatMap(UInt64.init), revision > start,
                              request["op"] as? String != "retry" || source["edit"] == saved.original.id.uuidString
                        else { throw ActivationError.recovery }
                        response["captured"] = saved.original.id.uuidString
                        response["saved"] = ["book": visit.book.uuidString, "visit": visit.session.uuidString,
                                             "page": visit.page.uuidString, "from": String(start),
                                             "edit": saved.original.id.uuidString, "revision": String(revision)]
                    }
                    if ["usePen", "useEraser", "saveTool"].contains(request["op"] as? String ?? "") {
                        response["erasing"] = erasing
                        response["tool"] = pen.reply
                    }
                    reply.send(response)
                } catch {
                    if case ActivationError.recovery = error { shelf.requireRecovery() }
                    if let nav = navigation, request["op"] as? String != "retry",
                       let book = shelf.book, !shelf.needsRecovery, book.pages.pendingPageIDs.isEmpty {
                        nav.interrupt()
                        await reloadGrid(nav, book)
                    }
                    let message = shelf.needsRecovery ? "Reopen Folio to check the last page change."
                        : error is InkNotebookError ? "Retry the unsaved ink before leaving this page."
                        : (error as? WritingRefusal)?.message ?? "That change couldn’t be completed. Try again."
                    reply.send(["ok": false, "error": message])
                }
            }
        }
    }

    override func destroy() {
        MainActor.assumeIsolated {
            surface?.capture()
            closed = true
            generation = UUID()
            endGrid()
            surface?.retire()
        }
    }

    @MainActor
    private func captureLateChange() -> Bool {
        guard let surface, surface.ownsVisit else { return false }
        return surface.capture() != nil
    }

    @MainActor
    private func makeNavigation(turn: Bool = false, draining captured: InkPages.Edit? = nil) -> NotebookNavigation? {
        // A final capture already queued its one ordinary save. Observe its
        // outcome instead of preparing or retrying the same edit a second time.
        let drain = tail
        return NotebookNavigation(current: { [weak self] in
            guard let self, let visit = self.visit, let active = self.shelf?.book,
                  self.shelf?.needsRecovery == false, let canvas = self.surface,
                  canvas.canvasMounted, let viewport = canvas.viewport else { return nil }
            guard canvas.allowsTransition, !turn || canvas.fittedForTurn,
                  !self.captureLateChange() else { return nil }
            let ink: NotebookNavigation.Swipe.Ink
            if let draft = active.pages.pendingEdit(on: visit.page) {
                ink = captured == draft ? .needsCommit(.init(original: draft, session: visit.session)) : .blocked
            } else { ink = .saved(self.acknowledged) }
            return (active, .init(session: visit.session, pages: active.orderedIDs, viewport: viewport,
                                  ink: ink, pencilIdle: canvas.allowsTransition,
                                  navigationIdle: !self.closed, horizontalPanRoom: 0))
        }, save: { [weak self] edit in
            guard captured == edit.original else { return nil }
            await drain?.value
            guard let self, let visit = self.visit, visit.session == edit.session, visit.page == edit.pageID,
                  let book = self.shelf?.book, self.savingPage == nil, self.acknowledged == edit,
                  book.pages.pendingPageIDs.isEmpty, let saved = book.pages.savedRevision(for: edit.original),
                  book.pages.snapshot(for: visit.page)?.revision == saved else { return nil }
            return edit
        }, decode: { _ = try decodeDrawing($0) })
    }

    @MainActor
    private func presentPages(_ book: any WritingBook, current: () -> Bool) async throws {
        guard navigation == nil else { throw ActivationError.stale }
        let shown = try await previews(book, current: current)
        guard current(), let owner = makeNavigation(), owner.presentPages() != nil else {
            throw ActivationError.unavailable
        }
        thumbnails = shown
        navigation = owner
    }

    // No web command or gesture recognizer can opt in. The host must first
    // qualify fitted geometry, contact exclusion and cancellation on hardware.
    @MainActor
    func beginPageSwipe(on session: UUID, canvas: UUID, at point: CGPoint,
                        singleDirectFinger: Bool) -> NotebookNavigation.Swipe.Token? {
        guard contactsQualified, let surface, surface.canvasVisit == canvas, visit?.session == session,
              let book = shelf?.book as? CatalogBook, let page = book.active else { return nil }
        if let finger {
            if !locked || !singleDirectFinger { cancelPageSwipe(finger) }
            return nil
        }
        guard singleDirectFinger, !locked, controlsReady, surface.fittedForTurn else { return nil }
        surface.capture()
        let edit = book.pages.pendingEdit(on: page)
        guard let owner = makeNavigation(turn: true, draining: edit),
              let token = owner.begin(at: point, singleDirectFinger: singleDirectFinger) else { return nil }
        navigation = owner
        finger = token
        controlID = UUID()
        surface.updateInput()
        changed()
        return token
    }

    @MainActor
    fileprivate func checkTrackedFit(_ sender: InkSurface) {
        guard surface === sender, let finger, !sender.fittedForTurn else { return }
        cancelPageSwipe(finger)
    }

    @MainActor
    func cancelPageSwipe(_ token: NotebookNavigation.Swipe.Token) {
        guard finger == token else { return }
        navigation?.interrupt()
        if !locked {
            endGrid()
            surface?.updateInput()
            canvasChanged()
        }
    }

    @MainActor
    func releasePageSwipe(_ token: NotebookNavigation.Swipe.Token, at point: CGPoint,
                          singleDirectFinger: Bool) async -> NotebookNavigation.Reply {
        guard !locked, !closed, contactsQualified, finger == token,
              let nav = navigation, let shelf, let source = visit else { return .ignored }
        locked = true
        defer {
            if navigation === nav { endGrid() }
            controlID = UUID()
            locked = false
            surface?.updateInput()
            changed()
        }
        let result = await nav.release(token, at: point, singleDirectFinger: singleDirectFinger)
        if case .reconcile = result { shelf.requireRecovery() }
        if case .selected(let id) = result {
            guard !closed, navigation === nav, let selected = visit, selected.book == source.book,
                  selected.session != source.session, selected.page == id, savingPage == nil,
                  shelf.book?.pages.pendingPageIDs.isEmpty == true else {
                shelf.requireRecovery()
                return .reconcile
            }
            acknowledged = nil
        }
        return result
    }

    @MainActor
    private func previews(_ book: any WritingBook, startingAt offset: Int? = nil,
                          current: () -> Bool) async throws -> PageThumbnails {
        let order = book.orderedIDs
        guard let owner = visit, surface?.canvasMounted == true, let viewport = surface?.viewport,
              let active = order.firstIndex(of: owner.page) else { throw ActivationError.stale }
        let capacity = PageThumbnails.capacity
        let start = offset ?? (active / capacity * capacity)
        guard order.indices.contains(start), start % capacity == 0 else { throw ActivationError.stale }
        var displayed = PageThumbnails(start: start)
        for id in order.dropFirst(start).prefix(capacity) {
            guard current(), !Task.isCancelled else { throw ActivationError.stale }
            let stored = try? await book.pages.committedPage(id)
            guard current(), !Task.isCancelled, surface?.canvasMounted == true, visit == owner, shelf?.book === book,
                  book.orderedIDs == order, book.pages.pendingPageIDs.isEmpty else { throw ActivationError.stale }
            displayed.append(book: owner.book, page: id, stored: stored, paper: viewport.frame.paper)
        }
        return displayed
    }

    @MainActor
    private func reloadGrid(_ nav: NotebookNavigation, _ book: any WritingBook) async {
        guard surface?.canvasMounted == true, let ticket = nav.grid else { return }
        let first = thumbnails.start
        thumbnails = PageThumbnails()
        if let next = try? await previews(book, startingAt: first, current: {
            !self.closed && self.navigation === nav && nav.grid == ticket
        }) { thumbnails = next }
    }

    @MainActor
    private func perform(_ request: [String: Any], shelf: NotebookActivation, first: inout PageCreation?,
                         current: () -> Bool) async throws -> NotebookNavigation.Edit? {
        guard let op = request["op"] as? String,
              let name = request["book"] as? String, let id = UUID(uuidString: name),
              let requested = request["page"] as? String,
              let revision = request["revision"] as? String,
              op == "openPage" || revision.isEmpty else { throw ActivationError.stale }
        if op == "openFirstPage" {
            guard name == id.uuidString, let source = request["source"] as? [String: String],
                  let session = source["visit"].flatMap(UUID.init(uuidString:)) else { throw ActivationError.stale }
            first = try await shelf.openFirstPage(id, requested: requested, source: session, current: current,
                                                  decode: { _ = try decodeDrawing($0) })
            acknowledged = nil
            return nil
        }
        guard let page = UUID(uuidString: requested) else { throw ActivationError.stale }
        if op == "openNotebook" {
            guard let source = request["source"] as? [String: String],
                  let session = source["visit"].flatMap(UUID.init(uuidString:)) else { throw ActivationError.stale }
            try await shelf.activate(id, page: page, source: session, current: current,
                                     decode: { _ = try decodeDrawing($0) })
            acknowledged = nil
            return nil
        }
        guard let book = shelf.book, let visit, visit.book == id,
              op == "openPage" || page == visit.page else { throw ActivationError.stale }
        if op == "retry" {
            guard book.pages.pendingPageIDs == [page], let edit = book.pages.pendingEdit(on: page) else {
                throw WritingRefusal("There is no current unsaved edit to retry.")
            }
            try await persist(edit, owner: visit, in: book)
            if let nav = navigation { await reloadGrid(nav, book) }
            return .init(original: edit, session: visit.session)
        }
        guard book.pages.pendingPageIDs.isEmpty else { throw InkNotebookError.unsavedInk }
        if let nav = navigation, let ticket = nav.grid {
            if op == "dismissPages" { nav.dismiss(ticket); endGrid(); return nil }
            if op == "earlierPages" || op == "laterPages" {
                let direction = op == "earlierPages" ? -1 : 1
                let offset = thumbnails.start + direction * PageThumbnails.capacity
                let next = try await previews(book, startingAt: offset, current: current)
                guard current(), nav.grid == ticket else { throw ActivationError.stale }
                nav.interrupt()
                thumbnails = next
                return nil
            }
            // The legacy insertion regression still exercises its lower-level
            // ownership checks on Linux. No iPad grid command can append.
            #if os(Linux)
            if op == "newPage" {
                let before = book.orderedIDs
                // This grid ticket is independent of any fitted gesture.
                try await book.addFromOrganizer(current: current)
                guard let added = book.active, !before.contains(added), book.orderedIDs == before + [added],
                      let blank = book.pages.snapshot(for: added), blank.revision == 0,
                      blank.archive.isEmpty, book.pages.pendingPageIDs.isEmpty else { throw ActivationError.recovery }
                acknowledged = nil
                endGrid()
                return nil
            }
            #endif
            guard op == "openPage", let rev = UInt64(revision), String(rev) == revision,
                  thumbnails.contains(id, page, rev),
                  let committed = try? await book.pages.committedPage(page),
                  committed.revision == rev, current(), nav.grid == ticket else {
                nav.interrupt()
                throw ActivationError.stale
            }
            switch await nav.choose(page, revision: rev, in: ticket) {
            case .selected(let target) where target == page:
                guard book.paperSession != visit.session else { throw ActivationError.recovery }
                acknowledged = nil
                endGrid()
            case .reconcile: throw ActivationError.recovery
            default: throw WritingRefusal("That page couldn’t be opened. Choose a page again.")
            }
            return nil
        }
        switch op {
        case "showPages":
            try await presentPages(book, current: current)
        case "library":
            try await shelf.leave(visit: visit, current: current)
            acknowledged = nil
        case "undo", "redo":
            let edit = op == "undo" ? book.pages.undo(on: page) : book.pages.redo(on: page)
            guard let edit, let snapshot = book.pages.snapshot(for: page) else { throw ActivationError.stale }
            surface?.replaceDrawing(try decodeDrawing(snapshot.archive), owner: visit)
            try await persist(edit, owner: visit, in: book)
            return .init(original: edit, session: visit.session)
        case "usePen", "useEraser":
            eraserOwner = op == "useEraser" ? visit : nil
            surface?.refreshTool()
        case "saveTool":
            guard let tool = PenSettings(request: request["tool"]), let keep = request["erasing"] as? Bool,
                  !keep || (erasing && tool.color == pen.color && tool.recents == pen.recents && tool.custom == pen.custom)
            else { throw WritingRefusal("Invalid pen settings.") }
            try book.updateTool(tool)
            guard book.tool == tool else { throw ActivationError.recovery }
            if !keep { eraserOwner = nil }
            surface?.refreshTool()
        default: throw WritingRefusal("Unknown writing action.")
        }
        return nil
    }

    @MainActor
    fileprivate func edited(_ archive: Data, owner: WritingVisit, from sender: InkSurface) {
        guard !closed, surface === sender, visit == owner, let book = shelf?.book,
              let edit = book.pages.replace(archive, on: owner.page) else { return }
        // Stage immediately, before an earlier operation resumes on the queue.
        if let finger { cancelPageSwipe(finger) }
        else { navigation?.interrupt() }
        controlID = UUID()
        acknowledged = nil
        if navigation != nil { thumbnails = PageThumbnails() }
        enqueue { [self] _ in
            try? await persist(edit, owner: owner, in: book)
            if let nav = navigation, nav.grid != nil {
                await reloadGrid(nav, book)
                changed()
            }
        }
    }

    @MainActor
    private func persist(_ edit: InkPages.Edit, owner: WritingVisit, in book: any WritingBook) async throws {
        guard visit == owner, shelf?.book === book, owner.page == edit.pageID,
              book.pages.pendingEdit(on: edit.pageID) == edit,
              let before = book.pages.snapshot(for: edit.pageID) else { throw ActivationError.stale }
        savingPage = edit.pageID
        acknowledged = nil
        controlID = UUID()
        changed()
        defer {
            savingPage = nil
            changed()
        }
        guard try await book.pages.persist(edit), visit == owner, shelf?.book === book,
              book.active == owner.page, book.orderedIDs.contains(owner.page),
              let after = book.pages.snapshot(for: edit.pageID), !after.pending else { throw ActivationError.stale }
        guard after.archive == before.archive, after.revision > before.revision,
              book.pages.pendingPageIDs.isEmpty, book.pages.savedRevision(for: edit) == after.revision else {
            shelf?.requireRecovery()
            surface?.updateInput()
            throw ActivationError.recovery
        }
        acknowledged = .init(original: edit, session: owner.session)
    }

    @MainActor
    fileprivate func interrupt(_ sender: InkSurface) {
        // Even if the same page, view and geometry return before dequeue,
        // a contact or loss of attachment retires the original grid.
        guard sender === surface else { return }
        generation = UUID()
        if let finger { cancelPageSwipe(finger) }
        else { navigation?.interrupt() }
        canvasChanged()
    }

    @MainActor
    fileprivate func canvasChanged() {
        controlID = UUID()
        DispatchQueue.main.async { [weak self] in self?.changed() }
    }

    @MainActor
    private func changed() {
        if !closed { context.changed("writing") }
    }
}

let exactModule: ExactModule.Type = FolioInkModule.self

private struct WritingRefusal: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

private func decodeDrawing(_ data: Data) throws -> PKDrawing {
    if data.isEmpty { return PKDrawing() }
    return try PKDrawing(data: data)
}

private final class FolioInk: ExactNativeInstance {
    private let surface: InkSurface

    init(module: FolioInkModule, props: [String: String], events: ExactNativeEvents) throws {
        surface = try MainActor.assumeIsolated {
            let surface = InkSurface(module: module)
            try module.mount(surface, props: props)
            return surface
        }
        super.init(events: events)
    }

    override var view: ExactNativeView { surface }

    override func setProps(_ props: [String: String]) throws {
        try MainActor.assumeIsolated { try surface.project(props) }
    }

    override func destroy() {
        MainActor.assumeIsolated { surface.detach() }
    }
}

private final class InkCanvas: PKCanvasView {
    private let pageUndoManager = UndoManager()
    override var undoManager: UndoManager? { pageUndoManager }
}

@MainActor
private final class InkSurface: UIView, PKCanvasViewDelegate {
    private let module: FolioInkModule
    private var canvas: PKCanvasView?
    var ownsVisit: Bool {
        !retired && canvas != nil && owner != nil && owner == requested && owner == module.visit
    }
    var canvasMounted: Bool {
        guard let canvas, ownsVisit else { return false }
        return window != nil && canvas.window != nil && !isHidden && !canvas.isHidden
            && canvas.bounds.width > 0 && canvas.bounds.height > 0
    }
    var visibleStrokeCount: Int { canvasMounted ? canvas?.drawing.strokes.count ?? 0 : 0 }
    private var reportedMountedPage: WritingVisit?
    private var owner: WritingVisit?
    private var requested: WritingVisit?
    // The mounted writer currently fills the paper region without horizontal
    // pan. This geometry is for the selection guard, never a synthetic swipe.
    var viewport: PaperViewport? {
        guard let owner, owner == module.visit else { return nil }
        return PaperViewport(pageID: owner.page, paper: bounds.size, size: bounds.size)
    }
    // A recognizer can veto admission before the delegate callback. Its
    // reset to possible is never an acknowledgement of settled Pencil ink.
    var drawingIdle: Bool { canvas?.drawingGestureRecognizer.state == .possible }

    // This writer currently maps one paper point to one canvas point.
    // Keep the grid independent of scroll position. For a fitted finger turn
    // validate live scroll geometry before reporting zero horizontal room.
    var fittedForTurn: Bool {
        guard let canvas, canvasMounted, drawingIdle, allowsTransition,
              canvas.bounds.size == bounds.size, canvas.zoomScale == 1,
              !canvas.isZooming, !canvas.isZoomBouncing, !canvas.isDragging,
              !canvas.isDecelerating, canvas.contentOffset == .zero,
              canvas.adjustedContentInset.left == 0, canvas.adjustedContentInset.right == 0,
              canvas.contentSize.width >= 0, canvas.contentSize.width <= bounds.width,
              bounds.width.isFinite, bounds.height.isFinite else { return false }
        return true
    }

    private var lastArchive: Data?
    private var retired = false
    private var usingTool = false
    private var settling = false
    private var settleGeneration = 0
    var allowsTransition: Bool { !usingTool && !settling }
    private(set) var canvasVisit = UUID()
    private var style: PenSettings?
    private var erasing = false
    private var toolNeedsUpdate = false
    private var tool: any PKTool = PKInkingTool(.pen, color: .black, width: 3)

    init(module: FolioInkModule) {
        self.module = module
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        reportMountIfChanged()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        reportMountIfChanged()
        module.checkTrackedFit(self)
    }

    private func reportMountIfChanged() {
        // The view can replace one attached canvas with another in a render pass.
        // Publish the new page even when attachment stayed true across the swap.
        let mountedPage = canvasMounted ? owner : nil
        guard !retired, mountedPage != reportedMountedPage else { return }
        reportedMountedPage = mountedPage
        if mountedPage == nil { module.interrupt(self) }
        else { module.canvasChanged() }
    }

    var awaitingProjection: FolioInkModule.FirstProjection?

    func project(_ props: [String: String]) throws {
        guard !retired else { return }
        if awaitingProjection != nil { try module.mount(self, props: props) }
        else { try setProps(props) }
    }

    func setProps(_ props: [String: String]) throws {
        guard !retired else { return }
        defer { reportMountIfChanged() }
        guard let current = module.visit, current.matches(props), let snapshot = module.selected(current) else {
            // Late props for a prior visit cannot disarm a newer canvas.
            updateInput()
            return
        }
        guard ["pen", "eraser"].contains(props["inkTool"] ?? "pen"),
              PenSettings.rgb(module.pen.color) != nil, (0.5...12).contains(module.pen.width) else {
            throw ExactNativeRefusal("Unknown Folio ink tool.")
        }
        requested = current
        // Old render props cannot change tools. The serialized owner is authoritative.
        refreshTool()

        if current != owner {
            let drawing = try decodeDrawing(snapshot.archive)
            capture()
            install(drawing, owner: current)
        }

        applyTool()
        updateInput()
    }

    func updateInput() {
        // Selection can round-trip before Exact delivers the next props. Force
        // that update to reload the page instead of reusing the disabled canvas.
        if let owner, module.selected(owner) == nil {
            disconnectCanvas()
            self.owner = nil
        }
        let acceptsInput = owner.map { module.acceptsInk(on: $0) } == true && owner == requested
        if !acceptsInput {
            capture()
            canvas?.resignFirstResponder()
        }
        canvas?.isUserInteractionEnabled = acceptsInput
    }

    private func disconnectCanvas() {
        canvas?.delegate = nil
        canvas?.isUserInteractionEnabled = false
        usingTool = false
        settling = false
        settleGeneration += 1
    }

    func retire() {
        retired = true
        disconnectCanvas()
    }

    func detach() {
        capture()
        retire()
        module.detach(self)
    }

    func replaceDrawing(_ drawing: PKDrawing, owner: WritingVisit) {
        guard self.owner == owner else { return }
        install(drawing, owner: owner)
        updateInput()
    }

    private func install(_ drawing: PKDrawing, owner: WritingVisit) {
        disconnectCanvas()
        canvas?.removeFromSuperview()
        canvasVisit = UUID()
        let next = InkCanvas(frame: bounds)
        next.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        next.backgroundColor = .clear
        #if targetEnvironment(simulator)
        next.drawingPolicy = .anyInput
        #else
        next.drawingPolicy = .pencilOnly
        #endif
        next.tool = tool
        next.drawing = drawing
        lastArchive = next.drawing.dataRepresentation()
        canvas = next
        self.owner = owner
        next.delegate = self
        addSubview(next)
        reportMountIfChanged()
        toolNeedsUpdate = false
    }

    private func current(_ sender: PKCanvasView) -> Bool {
        !retired && owner != nil && sender === canvas
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        if current(canvasView), canvasView.isUserInteractionEnabled {
            usingTool = true
            module.interrupt(self)
        }
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard current(canvasView), !usingTool else { return }
        capture()
        settleStroke()
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        guard current(canvasView) else { return }
        usingTool = false
        capture()
        settleStroke()
        applyTool()
    }

    private func settleStroke() {
        settleGeneration += 1
        let generation = settleGeneration
        settling = true
        module.interrupt(self)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.settleGeneration == generation, !self.usingTool else { return }
            self.capture()
            self.settling = false
            self.module.canvasChanged()
        }
    }

    @discardableResult
    func capture() -> (owner: WritingVisit, drawing: PKDrawing)? {
        guard let canvas, let owner else { return nil }
        let drawing = canvas.drawing
        let archive = drawing.dataRepresentation()
        guard archive != lastArchive else { return nil }
        lastArchive = archive
        module.edited(archive, owner: owner, from: self)
        return (owner, drawing)
    }

    private func applyTool() {
        guard !usingTool, toolNeedsUpdate, let canvas else { return }
        canvas.tool = tool
        toolNeedsUpdate = false
    }

    func refreshTool() {
        let pen = module.pen
        guard style != pen || erasing != module.erasing else { return }
        erasing = module.erasing
        if erasing {
            tool = PKEraserTool(.vector)
        } else {
            guard let rgb = PenSettings.rgb(pen.color), (0.5...12).contains(pen.width) else { return }
            let color = UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                                green: CGFloat((rgb >> 8) & 255) / 255,
                                blue: CGFloat(rgb & 255) / 255, alpha: 1)
            let allowed = PKInkingTool.InkType.pen.validWidthRange
            let width = min(max(CGFloat(pen.width), allowed.lowerBound), allowed.upperBound)
            tool = PKInkingTool(.pen, color: color, width: width)
        }
        style = pen
        toolNeedsUpdate = true
        applyTool()
    }
}
#else
let exactModule: ExactModule.Type = ExactModule.self
#endif
