#if os(iOS)
import Foundation
import PencilKit
import UIKit

final class FolioInkModule: ExactModule {
    override class var views: [String: ExactNativeFactory] {
        let ink = ExactNativeFactory(for: FolioInkModule.self) { module, props, events in
            try FolioInk(module: module, props: props, events: events)
        }
        #if canImport(UIKit) && canImport(PDFKit)
        let preview = ExactNativeFactory(for: FolioInkModule.self) { module, props, events in
            OrganizerTile(props: props, events: events) { [weak module] in module?.currentPreviews() }
        }
        #if os(iOS)
        let boards = ExactNativeFactory(for: FolioInkModule.self) { module, props, events in
            try MainActor.assumeIsolated {
                guard let visit = props["visitId"].flatMap(UUID.init(uuidString:)),
                      let owner = module.navigation, case .library(let shelf)? = owner.committedLocation,
                      shelf.visit == visit else { throw BoardFault.stale }
                let access = BoardAccess(catalog: BoardCatalog(shelf), failedJump: module.boardFailure) { [weak module] id, link in
                    guard let module else { return false }
                    return await module.followBoardLink(id, link, visit: visit)
                }
                let resume = props["resumeId"].flatMap(UUID.init(uuidString:))
                return try BoardInstance(root: module.context.data, events: events, access:access,
                    initialTitle: props["createMode"] == "new" ? (props["initialTitle"] ?? "") : nil,
                    resume: resume == module.returnBoard ? resume : nil) { [weak module] in
                        guard module?.navigation?.committedLocation?.visit == visit else { return }
                        module?.returnBoard = nil
                        module?.boardFailure = false
                        events.submit()
                    }
            }
        }
        return ["folio-ink": ink, "folio-thumbnail": preview, "folio-board": boards]
        #else
        return ["folio-ink": ink, "folio-thumbnail": preview]
        #endif
        #else
        return ["folio-ink": ink]
        #endif
    }

    #if canImport(PDFKit)
    @MainActor fileprivate var library: PDFLibrary<PDFPicker.Background>?
    @MainActor private var picker: PDFPicker?
    #endif
    @MainActor private var notebook: InkNotebook?
    @MainActor private var returnBoard: UUID?
    @MainActor private var boardFailure = false

    #if os(iOS) || BOARD_ROUTE_TEST
    @MainActor
    fileprivate func followBoardLink(_ id: UUID, _ link: BoardLink, visit: UUID) async -> Bool {
        guard let owner = navigation, let source = notebook, filingIdle(owner,source,locks:0),
              owner.canFile(visit:visit) else { return false }
        lockInput()
        return await withCheckedContinuation { result in
            enqueue { [self] session in
                defer { unlockInput() }
                guard (try? session.get()) === source, filingIdle(owner,source,locks:1),
                      owner.canFile(visit:visit) else { result.resume(returning:false); return }
                let opened = await owner.follow(link,visit:visit)
                // A failed second hop may already have committed a notebook switch.
                // Publish only the settled owner and never claim a fallback is the target.
                if owner.committedLocation?.visit != visit || owner.routes.needsRecovery {
                    activate(owner.writer)
                    returnBoard = id
                    boardFailure = !opened
                    changed()
                }
                result.resume(returning:opened)
            }
        }
    }
    #endif
    @MainActor private var navigation: WriterNavigation?
    @MainActor private var tail: Task<Void, Never>?
    @MainActor private var savingPage: UUID?
    @MainActor private var closed = false
    @MainActor private var inputLocks = 0
    @MainActor private weak var surface: InkSurface?
    @MainActor private var lasso: PencilLasso?
    @MainActor private var lassoBusy = false
    // Keep only the last issued Lasso edit identity per page, never a
    // second archive or history. It also fences a retired Pen-only canvas.
    @MainActor fileprivate var lassoEdits = [UUID: InkPages.Edit]()

    #if canImport(UIKit) && canImport(PDFKit)
    // One selection belongs to one mounted canvas and saved order. Replace its
    // ticket after every toggle, including when the selected set becomes empty.
    private struct PageGrant {
        var ticket = UUID().uuidString
        let source: NotebookRoutes.Page
        let trash: UUID?
        weak var canvas: PKCanvasView?
        var selection: PageSelection?
    }
    @MainActor private var pageGrant: PageGrant?

    @MainActor
    private func presentPages(_ state: inout [String: Any], _ owner: WriterNavigation) {
        guard !closed, inputLocks == 0, !lassoBusy, savingPage == nil, !owner.routes.busy,
              !owner.routes.needsRecovery, let library, library.canOrganizePages,
              owner.writer === library.current.writer, owner.writer === notebook,
              case .page(let page)? = owner.committedLocation, let canvas = surface?.organizerCanvas else {
            if pageGrant?.selection != nil {
                pageGrant = nil
                surface?.updateInput()
            }
            pageGrant = nil
            return
        }
        if pageGrant?.source != page || pageGrant?.canvas !== canvas ||
            pageGrant?.trash != library.pageTrashGeneration {
            pageGrant = PageGrant(source: page, trash: library.pageTrashGeneration, canvas: canvas)
            surface?.updateInput()
        }
        guard let grant = pageGrant else { return }
        state["pageTicket"] = grant.ticket
        state["pageSelecting"] = grant.selection != nil
        state["selectedPages"] = grant.selection?.selection.map(\.uuidString) ?? []
        state["pageTrash"] = grant.trash?.uuidString ?? ""
    }

    @MainActor
    private func organizePages(_ packet: [String: Any], reply: ExactReply) {
        let refused: [String: Any] = ["ok": false, "error": "Pages could not be changed."]
        guard let fields = packet as? [String: String], fields.count == 10,
              let action = fields["action"], let value = fields["value"],
              var grant = pageGrant, fields["ticket"] == grant.ticket,
              let command = WriterCommand(packet), let owner = navigation, let library,
              let view = surface, let canvas = grant.canvas else { return reply.send(refused) }
        func admitted(_ locks: Int) -> Bool {
            !closed && !Task.isCancelled && !lassoBusy && savingPage == nil && inputLocks == locks &&
                sheets?.isChoosing != true && navigation === owner && owner.accepts(command) &&
                owner.committedLocation == .page(grant.source) && owner.writer === notebook &&
                library.current.writer === notebook && surface === view && view.organizerCanvas === canvas &&
                view.idleForPageAction
        }
        guard admitted(0), library.canOrganizePages, grant.trash == library.pageTrashGeneration else {
            return reply.send(refused)
        }
        owner.routes.interrupt()
        let success: [String: Any] = ["ok": true, "error": "", "receipt": fields]
        let operation: PDFLibrary<PDFPicker.Background>.Operation?
        switch (action, grant.selection) {
        case ("begin", nil) where value.isEmpty && grant.trash == nil:
            guard let draft = PageSelection(displayed: grant.source, fixedPages: library.fixedPages)
                else { return reply.send(refused) }
            grant.selection = draft
            operation = nil
        case ("toggle", let draft?):
            guard let id = UUID(uuidString: value), draft.toggle(id) else { return reply.send(refused) }
            operation = nil
        case ("cancel", let draft?) where value.isEmpty:
            draft.cancel()
            grant.selection = nil
            operation = nil
        case ("duplicate", let draft?) where value.isEmpty: operation = .edit(draft, .duplicate)
        case ("trash", let draft?) where value.isEmpty: operation = .edit(draft, .trash)
        case ("move", let draft?):
            let anchor = UUID(uuidString: value)
            guard value.isEmpty || anchor != nil else { return reply.send(refused) }
            operation = .edit(draft, .move(before: anchor))
        case ("restore", nil):
            guard let generation = grant.trash, value == generation.uuidString else { return reply.send(refused) }
            operation = .restore(grant.source, generation)
        default: return reply.send(refused)
        }
        guard let operation else {
            grant.ticket = UUID().uuidString
            pageGrant = grant
            view.updateInput()
            changed()
            return reply.send(success)
        }
        pageGrant = nil
        lockInput()
        enqueue { [self] session in
            defer { unlockInput(); changed() }
            guard (try? session.get()) === owner.writer, admitted(1) else { return reply.send(refused) }
            do {
                try await library.organize(operation, admitted: { admitted(1) })
                retirePreviews()
                reply.send(success)
            } catch {
                reply.send(refused)
            }
        }
    }

    @MainActor private var previews: OrganizerPresentation?
    @MainActor private weak var trayAwaitingRead: InkSurface?
    @MainActor private var sheets: PaperChoices?
    @MainActor fileprivate var choosingPaper: Bool { sheets?.isChoosing == true }

    // Writable books can contain paper and PDF sheets. Use a one-use
    // grant tied to the last full writing frame and the exact saved order.
    private struct NotebookCopy {
        var destination: SavedShelf.Item?
        var inserting: Bool { destination != nil }
        let generation: UUID?
        var ticket = UUID().uuidString
        let page: NotebookRoutes.Page
        let size: CGSize
        let tray: String
        let edits: [InkPages.Edit?]
        weak var canvas: PKCanvasView?
        var choice: PageSelection?
    }
    @MainActor private var notebookCopy: NotebookCopy?

    @MainActor
    private func matches(_ copy: NotebookCopy, _ owner: WriterNavigation, locks: Int) -> Bool {
        guard !closed, !Task.isCancelled, !lassoBusy, savingPage == nil, inputLocks == locks,
              !organizerBlocksInput, sheets?.isChoosing != true, !owner.routes.busy,
              !owner.routes.needsRecovery, navigation === owner, let notebook, let library,
              !library.fixedPages, library.catalogGeneration == copy.generation, owner.writer === notebook, library.current.writer === notebook,
              owner.committedLocation == .page(copy.page), let canvas = copy.canvas,
              surface?.organizerCanvas === canvas, surface?.copySize == copy.size,
              surface?.copyTray == copy.tray else { return false }
        return copy.edits == copy.page.order.map { notebook.pages.snapshot(for: $0)?.latest }
    }

    @MainActor
    private func presentNotebookCopy(_ state: inout [String: Any], _ owner: WriterNavigation) {
        guard let surface, let size = surface.copySize, let canvas = surface.organizerCanvas,
              library?.fixedPages == false, case .page(let page)? = owner.committedLocation,
              page.order.count <= PDFImports.maxPages else {
            notebookCopy = nil
            return
        }
        if notebookCopy.map({ matches($0, owner, locks: 0) }) != true {
            let copy = NotebookCopy(generation: library?.catalogGeneration, page: page, size: size, tray: surface.copyTray,
                edits: page.order.map { owner.writer.pages.snapshot(for: $0)?.latest }, canvas: canvas)
            notebookCopy = matches(copy, owner, locks: 0) ? copy : nil
        }
        guard let copy = notebookCopy else { return }
        if copy.choice == nil && library?.canInsertPDF == true {
            state["insertTicket"] = copy.ticket
            state["inserting"] = copy.inserting
            state["insertTitle"] = copy.destination?.title ?? ""
        }
        state["notebookTicket"] = copy.ticket
        if let choice = copy.choice {
            state["pdfChoosing"] = true
            state["pdfSelection"] = choice.selection.map(\.uuidString)
        }
    }

    // Offer only on the current Library-created writable visit. The ticket
    // changes at confirmation and is consumed before presenting Files.
    @MainActor
    private func insertPDF(_ packet: [String: Any], reply: ExactReply) {
        let refused: [String: Any] = ["ok": false, "error": "Couldn’t insert PDF."]
        guard let fields = packet as? [String: String], fields.count == 7,
              let action = fields["action"], var copy = notebookCopy, copy.choice == nil,
              fields["ticket"] == copy.ticket, fields["book"] == copy.page.book.uuidString,
              fields["visit"] == copy.page.session.uuidString, fields["page"] == copy.page.pageID.uuidString,
              fields["revision"] == String(copy.page.revision),
              let owner = navigation, let library, let canvas = copy.canvas,
              let writer = notebook, let view = surface, picker == nil,
              matches(copy, owner, locks: 0) else { return reply.send(refused) }
        let success: [String: Any] = ["ok": true, "error": "", "receipt": fields]
        if action == "cancel" && copy.inserting {
            notebookCopy = nil
            view.updateInput()
            changed()
            return reply.send(success)
        }
        guard library.canInsertPDF, view.idleForPageAction,
              let saved = selected(copy.page.pageID), !saved.pending,
              saved.revision == copy.page.revision,
              let drawing = try? decodeDrawing(saved.archive), drawing == canvas.drawing else {
            return reply.send(refused)
        }
        func destination() -> SavedShelf.Item? {
            let filing = NotebookOrganization(root: library.ordinary.writer.paperDirectory)
            let catalog = library.shelf(visit: copy.page.session)
            return try? filing.read(catalog).shelf.items.first { $0.id == copy.page.book && $0.kind == .notebook }
        }
        if action == "begin", !copy.inserting, canvas.isUserInteractionEnabled {
            guard let target = destination() else { return reply.send(refused) }
            owner.routes.interrupt()
            copy.destination = target
            copy.ticket = UUID().uuidString
            notebookCopy = copy
            view.updateInput()
            changed()
            return reply.send(success)
        }
        guard copy.inserting, action == "after" || action == "end" else { return reply.send(refused) }
        notebookCopy = nil
        pageGrant = nil
        let selectedFile = PDFPicker()
        picker = selectedFile
        owner.routes.interrupt()
        inputLocks += 1
        view.updateInput()
        enqueue { [self] session in
            defer { picker = nil; unlockInput(); changed() }
            @MainActor func admitted() -> Bool {
                self.picker === selectedFile && self.surface === view &&
                    self.matches(copy, owner, locks: 1) && view.idleForPageAction &&
                    canvas.drawing == drawing
            }
            guard (try? session.get()) === writer, admitted() else { return reply.send(refused) }
            do {
                var response = success
                guard let file = try await selectedFile.choose(in: context) else {
                    response["cancelled"] = true
                    return reply.send(response)
                }
                guard admitted(), selectedFile.attached, destination() == copy.destination else { return reply.send(refused) }
                try await library.insertPDF(from: file, after: copy.page, atEnd: action == "end") {
                    admitted() && selectedFile.attached
                }
                retirePreviews()
                response["next"] = writer.paperSession.uuidString
                response["cancelled"] = false
                reply.send(response)
            } catch {
                reply.send(refused)
            }
        }
    }

    @MainActor
    private func chooseNotebookCopy(_ fields: [String: String], _ owner: WriterNavigation) -> Bool {
        guard var copy = notebookCopy, fields.count == 4, fields["ticket"] == copy.ticket,
              let id = fields["id"], matches(copy, owner, locks: 0),
              copy.canvas?.isUserInteractionEnabled == true else { return false }
        switch fields["action"] {
        case "begin":
            guard id.isEmpty, copy.choice == nil,
                  let choice = PageSelection(displayed: copy.page, fixedPages: false) else { return false }
            copy.choice = choice
            notebookCopy = copy
            owner.routes.interrupt()
        case "select", "deselect":
            guard let choice = copy.choice, let uuid = UUID(uuidString: id),
                  choice.selection.contains(uuid) == (fields["action"] == "deselect"),
                  choice.toggle(uuid) else { return false }
        case "cancel":
            guard id.isEmpty, let choice = copy.choice else { return false }
            choice.cancel()
            notebookCopy = nil
        default: return false
        }
        return true
    }

    @MainActor
    private func exportNotebook(_ packet: [String: Any], reply: ExactReply) {
        let refused: [String: Any] = ["ok": false, "error": "Couldn’t export this notebook."]
        guard let copy = notebookCopy, packet["ticket"] as? String == copy.ticket else {
            return reply.send(refused)
        }
        notebookCopy = nil
        guard let owner = navigation, let writer = notebook, let library, let canvas = copy.canvas,
              let command = WriterCommand(packet), let fields = packet as? [String: String],
              let job = PDFExport.Request(packet: packet, ticket: copy.ticket, owner: copy.page),
              job.pageIDs == copy.choice?.selection,
              let saved = selected(copy.page.pageID), let drawing = try? decodeDrawing(saved.archive) else {
            changed()
            return reply.send(refused)
        }
        func admitted(_ locks: Int) -> Bool {
            matches(copy, owner, locks: locks) && owner.accepts(command, writableExportFrom: copy.page) &&
                surface?.idleForPageAction == true && canvas.drawing == drawing
        }
        guard admitted(0), canvas.isUserInteractionEnabled else {
            changed()
            return reply.send(refused)
        }
        exporting = job
        owner.routes.interrupt()
        // Do not capture, flush or otherwise edit the canvas on export.
        inputLocks += 1
        canvas.isUserInteractionEnabled = false
        enqueue { [self] session in
            defer { exporting = nil; unlockInput(); changed() }
            guard (try? session.get()) === writer, admitted(1) else { return reply.send(refused) }
            do {
                let copied = try await exports.copies.sendToFiles(job, from: writer, owner: copy.page,
                                                                  size: copy.size, mixed: library.mixedPDFs, in: context) { admitted(1) }
                reply.send(["ok": true, "error": "", "copied": copied, "receipt": fields])
            } catch {
                reply.send(refused)
            }
        }
    }

    @MainActor private lazy var exports = PDFExportHost()
    @MainActor private var exporting: PDFExport.Request?

    @MainActor
    private func exportMount(_ navigation: WriterNavigation, locks: Int = 0) -> PDFExportHost.Mount? {
        guard !closed, inputLocks == locks, !lassoBusy, !navigation.routes.busy,
              !navigation.routes.needsRecovery, let pdf = library?.openedPDF,
              pdf.writer === notebook, navigation.writer === pdf.writer else { return nil }
        return PDFExportHost.Mount(pdf: pdf, canvas: surface?.pdfCanvas,
            current: navigation.committedLocation, fixedPages: library?.fixedPages == true,
            admitted: savingPage == nil)
    }

    @MainActor
    fileprivate func retireInsertion(_ sender: InkSurface) {
        guard surface === sender, notebookCopy?.inserting == true else { return }
        notebookCopy = nil
        sender.updateInput()
    }

    @MainActor
    fileprivate func retireExport(_ sender: InkSurface?) {
        guard surface === sender else { return }
        pageGrant = nil
        notebookCopy = nil
        if library?.fixedPages == false, let exporting { exports.copies.cancel(exporting) }
        exports.invalidate()
    }

    @MainActor
    private func selectPDF(_ packet: [String: Any], reply: ExactReply) {
        guard let fields = packet as? [String: String], let navigation,
              surface?.idleForPageAction == true,
              (library?.fixedPages == true
                ? surface?.pdfCanvas?.isUserInteractionEnabled == true && exports.update(fields, on: exportMount(navigation))
                : chooseNotebookCopy(fields, navigation)) else {
            changed()
            return reply.send(["ok": false, "error": "Couldn’t select PDF pages."])
        }
        changed()
        reply.send(["ok": true, "error": "", "receipt": fields])
    }

    @MainActor
    private func exportPDF(_ packet: [String: Any], reply: ExactReply) {
        let refused: [String: Any] = ["ok": false, "error": "Couldn’t export this PDF."]
        guard let navigation, let job = exports.take(packet, on: exportMount(navigation)) else {
            changed()
            return reply.send(refused)
        }
        guard let fields = packet as? [String: String], let command = WriterCommand(packet),
              let pdf = library?.openedPDF, let owner = surface, let canvas = owner.pdfCanvas,
              let saved = selected(job.page), let drawing = try? decodeDrawing(saved.archive) else {
            exports.complete(job)
            changed()
            return reply.send(refused)
        }
        func admitted(_ locks: Int) -> Bool {
            self.navigation === navigation && navigation.accepts(command) &&
                exports.admits(job, on: exportMount(navigation, locks: locks)) &&
                surface === owner && owner.pdfCanvas === canvas && owner.idleForPageAction &&
                canvas.drawing == drawing
        }
        guard admitted(0), canvas.isUserInteractionEnabled else {
            exports.complete(job)
            changed()
            return reply.send(refused)
        }
        exporting = job
        navigation.routes.interrupt()
        // Unlike departure, an export must never flush a canvas into storage.
        // The drawing above already matched the saved page.
        inputLocks += 1
        canvas.isUserInteractionEnabled = false
        enqueue { [self] session in
            defer { exports.complete(job); exporting = nil; unlockInput(); changed() }
            guard (try? session.get()) === pdf.writer, admitted(1) else { return reply.send(refused) }
            do {
                let copied = try await exports.copies.sendToFiles(job, from: pdf, in: context) { admitted(1) }
                reply.send(["ok": true, "error": "", "copied": copied, "receipt": fields])
            } catch {
                reply.send(refused)
            }
        }
    }

    @MainActor
    fileprivate func dismissPaper(_ sender: InkSurface, departing: Bool = false) {
        guard surface === sender, let sheets else { return }
        let open = sheets.isChoosing
        if departing { sheets.retire() } else if open { sheets.cancel() }
        if open { canvasChanged() }
    }

    @MainActor
    private func changePaper(_ packet: [String: Any], reply: ExactReply) {
        let refused: [String: Any] = ["ok": false, "error": "Paper could not be changed."]
        guard let fields = packet as? [String: String], fields.count == 9,
              let action = fields["action"], let token = fields["ticket"],
              let command = WriterCommand(packet), let navigation, let sheets,
              let owner = surface, let view = owner.underlay else { return reply.send(refused) }
        func admitted(_ locks: Int) -> Bool {
            guard !closed, inputLocks == locks, savingPage == nil, !lassoBusy,
                  self.navigation === navigation, navigation.accepts(command),
                  self.surface === owner, owner.underlay === view, owner.idleForPageAction,
                  case .page(let page)? = navigation.committedLocation else { return false }
            return sheets.accepts(token, action: action, view: view, page: page)
        }
        guard admitted(0) else { return reply.send(refused) }
        notebookCopy = nil
        navigation.routes.interrupt()
        lockInput()
        enqueue { [self] session in
            defer { unlockInput(); changed() }
            guard !Task.isCancelled, (try? session.get()) === navigation.writer,
                  admitted(1) else { return reply.send(refused) }
            do {
                try sheets.choose(action, on: view)
                reply.send(["ok": true, "error": "", "receipt": fields])
            } catch {
                reply.send(refused)
            }
        }
    }

    @MainActor
    private func currentPreviews() -> OrganizerPresentation? {
        guard let previews, let notebook, let surface, surface.canvasMounted,
              previews.book.writer === notebook, previews.paper == surface.bounds.size,
              owns(book: previews.source.book, visit: previews.source.session),
              notebook.active == previews.source.pageID,
              let page = notebook.pages.snapshot(for: previews.source.pageID),
              !page.pending, page.revision == previews.source.revision else { return nil }
        return previews
    }

    @MainActor
    fileprivate func measurePages(_ props: [String: String], on sender: InkSurface) {
        guard surface === sender else { return }
        currentPreviews()?.measure(props)
    }

    @MainActor
    private func previewStamp() -> String {
        if let current = currentPreviews() { return current.stamp }
        retirePreviews()
        guard !closed, inputLocks == 0, let library, let navigation, !navigation.routes.busy,
              let surface, surface.canvasMounted, case .page(let source)? = navigation.committedLocation,
              navigation.writer === notebook, library.current.writer === notebook,
              owns(book: source.book, visit: source.session) else { return "" }
        previews = OrganizerPresentation(source: source, paper: surface.bounds.size, library: library)
        return previews?.stamp ?? ""
    }
    #endif

    @MainActor
    private func retirePreviews() {
        #if canImport(UIKit) && canImport(PDFKit)
        previews?.retire()
        previews = nil
        #endif
    }

    #if canImport(UIKit) && canImport(PDFKit)
    @MainActor
    fileprivate func trayChanged(_ sender: InkSurface) {
        trayAwaitingRead = sender
        canvasChanged()
    }
    #endif

    @MainActor
    fileprivate func paperResized(_ sender: InkSurface) {
        #if canImport(UIKit) && canImport(PDFKit)
        guard surface === sender, let previews, previews.paper != sender.bounds.size else { return }
        retirePreviews()
        // A pending tray read samples the live bounds and creates a fresh
        // presentation. If it already sampled the old size, notify again.
        if trayAwaitingRead !== sender { canvasChanged() }
        #endif
    }

    @MainActor
    fileprivate func attach(_ surface: InkSurface) {
        guard self.surface !== surface else { return }
        retirePreviews()
        navigation?.routes.interrupt()
        let captured = self.surface?.retire() == true
        lasso?.retire()
        self.surface = surface
        // The replacement decoded its initial snapshot before the outgoing
        // owner had a chance to flush a final sample or silent restoration.
        if captured { surface.reloadSelectedDrawing() }
    }

    @MainActor
    fileprivate func detach(_ surface: InkSurface) {
        if self.surface === surface {
            #if canImport(UIKit) && canImport(PDFKit)
            retireExport(surface)
            #endif
            retirePreviews()
            navigation?.routes.interrupt()
            lasso?.retire()
            self.surface = nil
            canvasChanged()
        }
    }

    @MainActor
    fileprivate func selected(_ id: UUID) -> InkPages.Snapshot? {
        guard navigation?.inLibrary == false, notebook?.active == id else { return nil }
        return notebook?.pages.snapshot(for: id)
    }

    @MainActor
    private func bound(book: UUID?, visit: UUID?) -> Bool {
        guard let navigation, let notebook else { return false }
        return !navigation.inLibrary && navigation.book == book && notebook.paperSession == visit
    }

    @MainActor
    fileprivate func owns(book: UUID?, visit: UUID?) -> Bool {
        !closed && navigation?.routes.needsRecovery == false && bound(book: book, visit: visit)
    }

    @MainActor
    fileprivate func canCapture(_ sender: InkSurface, book: UUID?, visit: UUID?, page: UUID) -> Bool {
        // A final sample is allowed at the input fence, but never from an
        // earlier binding with the same page UUID or a replaced native view.
        surface === sender && bound(book: book, visit: visit) && notebook?.active == page
    }

    @MainActor
    fileprivate func acceptsInk(on id: UUID) -> Bool {
        #if canImport(UIKit) && canImport(PDFKit)
        if notebookCopy?.inserting == true { return false }
        #endif
        return !organizerBlocksInput && inputLocks == 0 && !lassoBusy && selected(id) != nil
    }

    @MainActor
    private var organizerBlocksInput: Bool {
        #if canImport(UIKit) && canImport(PDFKit)
        return pageGrant?.selection != nil || library?.pageOrderNeedsRecovery == true
        #else
        return false
        #endif
    }

    @MainActor
    private func enqueue(_ operation: @escaping @MainActor (Result<InkNotebook, Error>) async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            do {
                if notebook == nil {
                    let catalog: (any NotebookCatalog)?
                    #if canImport(PDFKit)
                    let books = try await PDFLibrary(root: context.data, blank: PKDrawing().dataRepresentation(),
                                                     reader: PDFPicker.reader, decode: { _ = try decodeDrawing($0) },
                                                     prepare: { try PDFPicker.prepare($0) })
                    let opened = books.ordinary.writer
                    catalog = books
                    #else
                    let opened = try InkNotebook(directory: context.data)
                    try await opened.resume(blank: PKDrawing().dataRepresentation())
                    if let id = opened.active {
                        let page = try await opened.pages.open(id)
                        _ = try decodeDrawing(page.archive)
                    }
                    catalog = nil
                    #endif
                    let owner = try WriterNavigation(writer: opened, catalog: catalog, settled: { [weak self] in
                        guard let self else { return false }
                        return !closed && !lassoBusy && savingPage == nil && surface?.allowsTransition != false
                    }, decode: { _ = try decodeDrawing($0) })
                    #if canImport(PDFKit)
                    library = books
                    #endif
                    navigation = owner
                    #if canImport(UIKit) && canImport(PDFKit)
                    sheets = PaperChoices(owner)
                    #endif
                    activate(owner.writer)
                }
                if let notebook { await operation(.success(notebook)) }
            } catch {
                await operation(.failure(error))
            }
        }
    }

    @MainActor
    private func activate(_ book: InkNotebook) {
        guard notebook !== book else { return }
        lasso?.retire()
        lassoEdits.removeAll()
        notebook = book
        lasso = PencilLasso(notebook: book)
    }

    #if canImport(PDFKit)
    @MainActor
    private func filingIdle(_ owner: WriterNavigation, _ book: InkNotebook, locks: Int) -> Bool {
        !closed && !Task.isCancelled && inputLocks == locks && !lassoBusy && savingPage == nil &&
            surface == nil && picker == nil && navigation === owner && notebook === book &&
            library?.current.writer === book && owner.writer === book && book.pages.pendingPageIDs.isEmpty
    }

    @MainActor
    private func fileNotebook(_ packet: [String: Any], reply: ExactReply) {
        let refusal: [String: Any] = ["ok": false, "error": "Couldn’t file this notebook."]
        guard let request = FilingVisit.Request(packet), let receipt = packet as? [String: String],
              let owner = navigation, let book = notebook, filingIdle(owner, book, locks: 0),
              owner.canFile(visit: request.visit) else { return reply.send(refusal) }
        owner.routes.interrupt()
        lockInput()
        enqueue { [self] session in
            defer {
                unlockInput()
                changed()
            }
            guard (try? session.get()) === book, filingIdle(owner, book, locks: 1),
                  let next = await owner.applyFiling(request, admitted: {
                      self.filingIdle(owner, book, locks: 1)
                  }) else { return reply.send(refusal) }
            if case .createNotebook = request { activate(owner.writer) }
            reply.send(["ok": true, "error": "", "receipt": receipt, "nextVisit": next.uuidString])
        }
    }

    @MainActor
    private func importPDF(_ request: [String: Any], reply: ExactReply) {
        let refusal: [String: Any] = ["ok": false, "error": "Couldn’t open this PDF."]
        guard !closed, inputLocks == 0, savingPage == nil, surface == nil,
              request.count == 2, let raw = request["visit"] as? String,
              let visit = UUID(uuidString: raw), let navigation, navigation.canImport(visit: visit),
              let book = notebook else { return reply.send(refusal) }
        lockInput()
        enqueue { [self] session in
            defer { unlockInput() }
            guard !closed, (try? session.get()) === book, surface == nil,
                  navigation.canImport(visit: visit) else { return reply.send(refusal) }
            let picker = PDFPicker()
            self.picker = picker
            defer { self.picker = nil }
            let result = await navigation.importPDF(visit: visit, retainsOrigin: { picker.attached }) {
                try await picker.choose(in: self.context)
            }
            switch result {
            case .refused: return reply.send(refusal)
            case .cancelled: break
            case .selected:
                activate(navigation.writer)
                changed()
            }
            reply.send(["ok": true, "error": ""])
        }
    }
    #endif

    @MainActor
    private func replyState(_ reply: ExactReply, _ navigation: WriterNavigation, eraserModes: Bool, fitPage: Bool, boardLinks: Bool) {
        #if canImport(UIKit) && canImport(PDFKit)
        trayAwaitingRead = nil
        #endif
        surface?.finishToolChangeIfIdle()
        var state = navigation.state(saving: savingPage != nil, mounted: surface?.canvasMounted == true,
                                     strokes: surface?.visibleStrokeCount ?? 0, swipe: surface?.supportsTurns == true)
        if boardLinks { state["boardReturn"] = returnBoard?.uuidString ?? "" }
        if boardFailure && !navigation.inLibrary && state["error"] as? String == "" {
            state["error"] = "Linked page unavailable. Return to the board."
        }
        if surface?.paperFailed == true && !navigation.inLibrary {
            state["error"] = "The PDF page couldn’t be displayed. Return to Library and reopen it."
        }
        if surface?.maskRefused == true && surface?.canvasMounted == true && state["error"] as? String == "" {
            state["error"] = "Couldn’t preserve erased ink. The previous drawing was restored."
        }
        var frame = PencilLasso.Frame.unavailable
        if !closed, !lassoBusy, inputLocks == 0, let book = notebook,
           case .page? = navigation.committedLocation, let target = surface?.lassoTarget {
            frame = lasso?.frame(in: book, canvas: target.canvas, viewport: target.viewport) ?? .unavailable
        }
        let area = surface?.paperArea ?? .zero
        state["paperArea"] = ["left": Double(area.minX), "top": Double(area.minY),
                              "width": Double(area.width), "height": Double(area.height)]
        state["selection"] = frame.reply
        state["paperStyle"] = ""
        state["paperTicket"] = ""
        state["paperChoosing"] = false
        state["pageTicket"] = ""
        state["selectedPages"] = [String]()
        state["pageSelecting"] = false
        state["pageTrash"] = ""
        state["notebookTicket"] = ""
        state["insertTicket"] = ""
        state["inserting"] = false
        state["insertTitle"] = ""
        state["pdfSheet"] = false
        state["exportTicket"] = ""
        state["pdfChoosing"] = false
        state["pdfSelection"] = [String]()
        #if canImport(UIKit) && canImport(PDFKit)
        state["pdfSheet"] = surface?.usesPDF == true
        if library?.pageOrderNeedsRecovery != true {
            presentPages(&state, navigation)
            presentNotebookCopy(&state, navigation)
        }
        state["thumbnailSession"] = previewStamp()
        state["exportTicket"] = exports.ticket(for: exportMount(navigation)) ?? ""
        if let ids = exports.selection {
            state["pdfChoosing"] = true
            state["pdfSelection"] = ids.map(\.uuidString)
        }
        if !closed, inputLocks == 0, let surface, surface.canvasMounted, let view = surface.underlay,
           case .page(let page)? = navigation.committedLocation {
            sheets?.present(view, page: page, state: &state)
        }
        #else
        state["thumbnailSession"] = ""
        #endif
        state["canFile"] = false
        #if canImport(PDFKit)
        if let visit = navigation.filingVisit, let book = notebook, filingIdle(navigation, book, locks: 0) {
            state["canFile"] = navigation.canFile(visit: visit)
        }
        #endif
        state["fingerMode"] = surface?.fingerMode ?? ""
        let idle = !closed && !lassoBusy && inputLocks == 0 && savingPage == nil && !navigation.routes.busy
        state["fingerTicket"] = idle ? surface?.fingerTicket ?? "" : ""
        // Exact requires the exact fields requested by the installed entry.
        // Earlier clients know only the default whole-stroke Eraser.
        if eraserModes {
            state["eraserMode"] = surface?.installedEraser?.rawValue ?? ""
            state["eraserTicket"] = surface?.eraserTicket(idle: idle) ?? ""
        }
        if fitPage {
            state["fitTicket"] = surface?.fitTicket(location: idle ? navigation.committedLocation : nil) ?? ""
        }
        state["undoTicket"] = idle ? surface?.historyTicket("undo") ?? "" : ""
        state["redoTicket"] = idle ? surface?.historyTicket("redo") ?? "" : ""
        reply.send(state)
    }

    @MainActor
    fileprivate func lassoChanged(_ sender: InkSurface) {
        guard surface === sender else { return }
        navigation?.routes.interrupt()
        lasso?.retire()
        canvasChanged()
    }

    @MainActor
    fileprivate func drag(_ sample: String, on owner: InkSurface, canvas: PKCanvasView,
                          viewport: LassoViewport) -> PencilLasso.Drag? {
        guard surface === owner, inputLocks == 0, !lassoBusy, savingPage == nil, let notebook else { return nil }
        return lasso?.drag(sample, in: notebook, canvas: canvas, viewport: viewport)
    }

    @MainActor
    private func dispatchLasso(_ request: [String: Any], reply: ExactReply) {
        let ticket = request["ticket"] as? String
        let refused = ["ok": false, "error": "Select the ink again on this page."] as [String: Any]
        guard !closed, inputLocks == 0, savingPage == nil, let book = notebook, let lasso,
              let command = WriterCommand(request), let navigation, navigation.accepts(command),
              book.pages.pendingPageIDs.isEmpty, let owner = surface, let start = owner.lassoTarget,
              let payload = request as? [String: String] else {
            if let ticket { surface?.endDrag(matching: ticket) }
            reply.send(refused)
            return
        }
        if payload["action"] == "move", let ticket, let path = payload["path"] {
            owner.holdDrop(ticket, path: path)
        } else if let ticket {
            owner.endDrag(matching: ticket)
        }
        // Keep ownership across the queue hop. No page or history action
        // can capture the previous drawing while this edit is being saved.
        navigation.routes.interrupt()
        lassoBusy = true
        enqueue { [self] session in
            var committed = false
            defer {
                if let ticket { owner.endDrag(matching: ticket) }
                lassoBusy = false
                surface?.updateInput()
                // The Exact operation refreshes writing on completion. Avoid a
                // second round trip that would retire a newly drawn handle.
                if !committed { changed() }
            }
            guard !closed, (try? session.get()) === book, surface === owner, navigation.accepts(command),
                  let live = owner.lassoTarget, live.canvas === start.canvas,
                  live.viewport == start.viewport, inputLocks == 0, savingPage == nil else {
                reply.send(refused)
                return
            }
            do {
                try await lasso.handle(payload, in: book, canvas: live.canvas, viewport: live.viewport) { edit, bytes in
                    try owner.renderLasso(bytes, edit: edit, on: live.canvas)
                    try await self.persist(edit, in: book, operationRefresh: true)
                }
                committed = true
                reply.send(["ok": true, "error": ""])
            } catch is LassoError {
                reply.send(refused)
            } catch {
                reply.send(["ok": false, "error": "Folio couldn’t save that change."])
            }
        }
    }

    override func later(_ request: [String: Any], reply: ExactReply) {
        MainActor.assumeIsolated {
            if request["op"] as? String == "state" {
                let fitPage = request["fitPage"] as? Bool == true
                let boardLinks = request["boardLinks"] as? Bool == true
                let eraserModes = request["eraserModes"] as? Bool == true
                if let navigation {
                    replyState(reply, navigation, eraserModes: eraserModes, fitPage: fitPage, boardLinks: boardLinks)
                } else {
                    enqueue { [self] _ in
                        guard let navigation else { return reply.fail("Folio couldn’t open its local notebook.") }
                        replyState(reply, navigation, eraserModes: eraserModes, fitPage: fitPage, boardLinks: boardLinks)
                    }
                }
                return
            }
            #if canImport(UIKit) && canImport(PDFKit)
            if request["op"] as? String == "insertPDF" {
                insertPDF(request, reply: reply)
                return
            }
            if notebookCopy?.inserting == true || picker != nil {
                return reply.send(["ok": false, "error": "Finish the PDF import first."])
            }
            if notebookCopy?.choice != nil, !["selectPDF", "exportPDF"].contains(request["op"] as? String ?? "") {
                return reply.send(["ok": false, "error": "Finish selecting pages for export first."])
            }
            if request["op"] as? String == "organizePages", library?.pageOrderNeedsRecovery != true {
                organizePages(request, reply: reply)
                return
            }
            if organizerBlocksInput {
                return reply.send(["ok": false, "error": "Finish organizing pages first."])
            }
            if exporting != nil {
                return reply.send(["ok": false, "error": "Finish exporting the PDF first."])
            }
            if request["op"] as? String == "selectPDF" {
                selectPDF(request, reply: reply)
                return
            }
            if request["op"] as? String == "exportPDF" {
                if library?.fixedPages == false { exportNotebook(request, reply: reply) }
                else { exportPDF(request, reply: reply) }
                return
            }
            #endif
            if lassoBusy {
                reply.send(["ok": false, "error": "Finish the selection change and try again."])
                return
            }
            #if canImport(PDFKit)
            if request["op"] as? String == "fileNotebook" {
                fileNotebook(request, reply: reply)
                return
            }
            if request["op"] as? String == "importPDF" {
                importPDF(request, reply: reply)
                return
            }
            #endif
            if request["op"] as? String == "fitPage" {
                guard !closed, inputLocks == 0, savingPage == nil, let navigation,
                      !navigation.routes.busy, case let .page(page)? = navigation.committedLocation,
                      let packet = request as? [String: String], let surface,
                      surface.fit(packet, on: page) else {
                    return reply.send(["ok": false, "error": "Finish the current gesture and try Fit again."])
                }
                return reply.send(["ok": true, "error": "", "receipt": packet])
            }
            if request["op"] as? String == "eraserMode" {
                // Tool installation is synchronous on the current canvas. Never
                // queue a request for a later contact, edit or page.
                guard !closed, inputLocks == 0, savingPage == nil, let navigation,
                      !navigation.routes.busy, case let .page(page)? = navigation.committedLocation,
                      let packet = request as? [String: String], let surface,
                      surface.switchEraser(packet, on: page) else {
                    reply.send(["ok": false, "error": "Eraser mode could not be changed."])
                    return
                }
                // switchEraser consumed the ticket and verified the installed tool.
                surface.selectionFeedback()
                changed()
                reply.send(["ok": true, "error": "", "receipt": packet])
                return
            }
            if request["op"] as? String == "fingerInput" {
                #if canImport(UIKit) && canImport(PDFKit)
                guard sheets?.isChoosing != true else {
                    return reply.send(["ok": false, "error": "Close the paper picker first."])
                }
                #endif
                // Main-actor only, no queue hop, no paint, capture or save.
                guard !closed, inputLocks == 0, savingPage == nil, let navigation,
                      let command = WriterCommand(request), navigation.accepts(command),
                      case .page? = navigation.committedLocation, let surface,
                      let mode = request["mode"] as? String, let ticket = request["ticket"] as? String,
                      surface.switchFinger(to: mode, ticket: ticket) else {
                    reply.send(["ok": false, "error": "Finger input could not be changed."])
                    return
                }
                changed()
                reply.send(["ok": true, "error": ""])
                return
            }
            if surface?.fingerMode == "swipe",
               let op = request["op"] as? String,
               ["lasso", "openPage", "newPage", "returnToLibrary", "saveTool", "undo", "redo"].contains(op) {
                reply.send(["ok": false, "error": "Tap Draw before using the writing tools."])
                return
            }
            #if canImport(UIKit) && canImport(PDFKit)
            if request["op"] as? String == "paper" {
                changePaper(request, reply: reply)
                return
            }
            #endif
            if request["op"] as? String == "lasso" {
                dispatchLasso(request, reply: reply)
                return
            }
            guard !closed, inputLocks == 0, let command = WriterCommand(request), let navigation,
                  navigation.accepts(command), command.op != "newPage" ||
                    (surface?.supportsTurns == false && surface?.fingerMode == ""),
                  command.op == "openNotebook" || command.op == "retry" || surface?.canvasMounted == true ||
                    (command.op == "returnToLibrary" && surface?.paperFailed == true) else {
                reply.send(["ok": false, "error": "That notebook or page is no longer available."])
                return
            }
            let tool = PenSettings(request: request["tool"])
            let origin = surface
            let history: (grant: HistoryGrant, receipt: [String: String])?
            if command.op == "undo" || command.op == "redo" {
                // Consume only the matching action, including on a busy refusal.
                // A repeated button press must ask for a fresh ticket.
                guard let packet = request as? [String: String], packet.count == 8,
                      let grant = origin?.takeHistory(command.op, ticket: packet["ticket"]) else {
                    reply.send(["ok": false, "error": "The drawing changed. Try again."])
                    return
                }
                history = (grant, packet)
            } else {
                history = nil
            }
            let pausesInk = history != nil || ["newPage", "openPage", "returnToLibrary", "openNotebook"].contains(command.op)
            navigation.routes.interrupt()
            if pausesInk {
                guard surface?.allowsTransition != false,
                      history == nil || surface?.drawingContactIdle == true else {
                    reply.send(["ok": false, "error": "Finish the current stroke and try again."])
                    return
                }
                lockInput()
            }
            enqueue { [self] session in
                defer { if pausesInk { unlockInput() } }
                do {
                    let notebook = try session.get()
                    guard !closed, navigation.accepts(command), surface === origin,
                          !pausesInk || surface?.allowsTransition != false else {
                        throw WritingRefusal("The page changed. Try again.")
                    }
                    if let history {
                        guard origin?.ownsHistory(history.grant, for: command.op) == true else {
                            throw WritingRefusal("The drawing changed. Try again.")
                        }
                        guard origin?.drawingContactIdle == true else {
                            throw WritingRefusal("Finish the current stroke and try again.")
                        }
                    }
                    try await perform(command, tool: tool, notebook: notebook, navigation: navigation)
                    if command.op == "openPage" || command.op == "newPage",
                       let origin, let source = command.source {
                        pageFeedback(origin, from: source, visit: command.visit, book: command.book)
                    }
                    var result: [String: Any] = ["ok": true, "error": ""]
                    if let history { result["receipt"] = history.receipt }
                    reply.send(result)
                } catch {
                    let message = error is InkNotebookError
                        ? "Retry the unsaved ink before leaving this page."
                        : (error as? WritingRefusal)?.message ?? "Folio couldn’t save that change."
                    reply.send(["ok": false, "error": message])
                }
            }
        }
    }

    override func destroy() {
        MainActor.assumeIsolated {
            closed = true
            #if canImport(UIKit) && canImport(PDFKit)
            retireExport(surface)
            sheets?.retire()
            #endif
            retirePreviews()
            #if canImport(PDFKit)
            picker?.cancel()
            #endif
            lasso?.retire()
            lasso = nil
            navigation?.routes.interrupt()
        }
    }

    @MainActor
    private func lockInput() {
        // Serialize the live drawing once, before the input fence. There is
        // no suspension between this capture and closing the same canvas.
        let origin = surface
        origin?.capture()
        inputLocks += 1
        surface?.updateInput(alreadyCaptured: surface === origin)
    }

    @MainActor
    private func unlockInput() {
        inputLocks -= 1
        surface?.updateInput()
    }

    @MainActor
    private func perform(_ command: WriterCommand, tool: PenSettings?, notebook: InkNotebook,
                         navigation: WriterNavigation) async throws {
        let pageID = command.page
        let op = command.op
        switch op {
        case "openPage", "returnToLibrary", "openNotebook":
            let result = await navigation.navigate(command)
            guard result == .selected else {
                if result == .reconcile { changed() }
                throw WritingRefusal("Couldn’t open that saved page.")
            }
            if op == "openNotebook" { returnBoard = nil; boardFailure = false }
            if navigation.inLibrary {
                surface?.retire()
                lasso?.retire()
                surface = nil
            } else {
                activate(navigation.writer)
            }
            changed()
        case "newPage":
            try await notebook.create(blank: PKDrawing().dataRepresentation())
            changed()
        case "undo", "redo":
            let edit = op == "undo" ? notebook.pages.undo(on: pageID) : notebook.pages.redo(on: pageID)
            guard let edit, let page = notebook.pages.snapshot(for: pageID) else {
                throw WritingRefusal("The drawing changed. Try again.")
            }
            let drawing = try decodeDrawing(page.archive)
            let selecting = surface?.usingLasso == true
            // The two halves of this synchronous replacement share the
            // operation's final refresh. Never suppress a later layout callback.
            replacingLasso = selecting
            surface?.replaceDrawing(drawing, pageID: pageID)
            replacingLasso = false
            try await persist(edit, in: notebook, operationRefresh: selecting)
            guard let saved = notebook.pages.snapshot(for: pageID), saved.latest == edit, !saved.pending else {
                throw WritingRefusal("The drawing changed. Try again.")
            }
        case "retry":
            let pending = notebook.pages.pendingPageIDs
            guard !pending.isEmpty else { throw WritingRefusal("There is no current unsaved edit to retry.") }
            for id in pending {
                try await saving(id) {
                    guard try await notebook.pages.retry(id) else {
                        throw WritingRefusal("A newer edit needs saving. Try again.")
                    }
                }
            }
        case "saveTool":
            guard let tool else { throw WritingRefusal("Invalid pen settings.") }
            try notebook.updateTool(tool)
            changed()
        default:
            throw WritingRefusal("Unknown writing action.")
        }
    }

    @MainActor
    fileprivate func interruptTurn(_ sender: InkSurface) {
        sender.clearPeek()
        if surface === sender { navigation?.routes.interrupt() }
    }

    @MainActor
    fileprivate func contact(_ sender: InkSurface) -> NotebookRoutes.Contact? {
        #if canImport(UIKit) && canImport(PDFKit)
        if notebookCopy?.inserting == true { return nil }
        #endif
        guard !organizerBlocksInput, !closed, !lassoBusy, inputLocks == 0, surface === sender, sender.canvasMounted, sender.allowsTransition,
              let navigation, !navigation.routes.busy, case let .page(page)? = navigation.committedLocation,
              let viewport = sender.fittedViewport(page.pageID) else { return nil }
        return .init(displayed: page, viewport: viewport, horizontalPanRoom: 0,
                     singleDirectFinger: true, pencilIdle: true)
    }

    @MainActor
    fileprivate func beginTurn(_ sender: InkSurface, at point: CGPoint) -> NotebookRoutes.Swipe.Token? {
        guard let contact = contact(sender) else { return nil }
        return navigation?.routes.begin(at: point, contact: contact)
    }

    @MainActor
    fileprivate func showTurn(_ sender: InkSurface, _ token: NotebookRoutes.Swipe.Token,
                              at point: CGPoint, contact: NotebookRoutes.Contact) {
        guard let hint = navigation?.routes.preview(token, at: point, contact: contact) else {
            return sender.clearPeek()
        }
        let append = hint.index == contact.displayed.order.count
        if append {
            guard notebook?.deleted == nil else { return sender.clearPeek() }
            #if canImport(UIKit) && canImport(PDFKit)
            guard library?.fixedPages != true else { return sender.clearPeek() }
            #endif
        }
        sender.showPeek(offset: hint.offset, title: append ? "New page" : "Page \(hint.index + 1)",
                        creationReady: append ? hint.ready : nil)
    }

    @MainActor
    fileprivate func finishTurn(_ sender: InkSurface, _ token: NotebookRoutes.Swipe.Token, at point: CGPoint) {
        guard let navigation, let contact = contact(sender) else { return interruptTurn(sender) }
        lockInput()
        enqueue { [self] _ in
            defer { unlockInput() }
            guard !closed, surface === sender, sender.canvasMounted, sender.allowsTransition,
                  sender.fittedViewport(contact.displayed.pageID)?.frame == contact.viewport.frame else {
                navigation.routes.interrupt()
                return
            }
            let result = await navigation.routes.release(token, at: point, contact: contact)
            if result == .selected {
                let old = contact.displayed
                pageFeedback(sender, from: old.pageID, visit: old.session, book: old.book)
            }
            if result == .selected || result == .reconcile { changed() }
        }
    }

    // Only the successful command or swipe owns this transition. Neither a
    // remount nor a state refresh can replay it, even after returning to A.
    @MainActor
    private func pageFeedback(_ origin: InkSurface, from source: UUID, visit: UUID, book: UUID) {
        guard !closed, surface === origin, case let .page(now)? = navigation?.committedLocation,
              now.book == book, now.session != visit, now.pageID != source else { return }
        origin.selectionFeedback()
        #if os(iOS)
        origin.prepareTurn(from: source, visit: visit, to: now)
        #endif
    }

    @MainActor
    fileprivate func beginErase(on id: UUID) -> InkPages.Erase? {
        notebook?.pages.beginErase(on: id)
    }

    @MainActor
    fileprivate func edited(_ archive: Data, pageID: UUID, erase: InkPages.Erase?) {
        guard let notebook, let edit = notebook.pages.replace(archive, on: pageID, erase: erase) else { return }
        navigation?.routes.interrupt()
        retirePreviews()
        #if canImport(UIKit) && canImport(PDFKit)
        notebookCopy = nil
        sheets?.cancel()
        #endif
        // Stage callback bytes immediately, even if a prior operation is suspended on disk.
        enqueue { [self] _ in
            try? await persist(edit, in: notebook)
        }
    }

    @MainActor
    private func persist(_ edit: InkPages.Edit, in notebook: InkNotebook, operationRefresh: Bool = false) async throws {
        try await saving(edit.pageID, autosave: true, operationRefresh: operationRefresh) {
            guard try await notebook.pages.persist(edit) else { throw WritingRefusal("That edit was superseded.") }
        }
    }

    @MainActor
    private func saving(_ pageID: UUID, autosave: Bool = false, operationRefresh: Bool = false, _ write: () async throws -> Void) async throws {
        savingPage = pageID
        // Keep the admission fence synchronous. A short autosave publishes only
        // its result, so the toolbar need not dim and flash Saving on each lift.
        let notice: Task<Void, Never>?
        if autosave {
            notice = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: 150_000_000) } catch { return }
                guard !Task.isCancelled, self?.savingPage == pageID else { return }
                self?.changed()
            }
        } else {
            notice = nil
            changed()
        }
        var saved = false
        defer {
            notice?.cancel()
            savingPage = nil
            if !operationRefresh || !saved { changed() }
        }
        try await write()
        saved = true
    }

    @MainActor private var replacingLasso = false

    @MainActor
    fileprivate func canvasChanged() {
        guard !replacingLasso else { return }
        DispatchQueue.main.async { [weak self] in self?.changed() }
    }

    @MainActor
    private func changed() {
        #if canImport(UIKit) && canImport(PDFKit)
        if previews != nil && currentPreviews() == nil { retirePreviews() }
        #endif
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
            try surface.setProps(props)
            return surface
        }
        super.init(events: events)
    }

    override var view: ExactNativeView { surface }

    override func setProps(_ props: [String: String]) throws {
        try MainActor.assumeIsolated { try surface.setProps(props) }
    }

    override func destroy() {
        MainActor.assumeIsolated { surface.detach() }
    }
}

private final class InkCanvas: PKCanvasView {
    #if canImport(UIKit) && canImport(PDFKit)
    weak var pdfPaper: PDFPaper?
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard super.point(inside: point, with: event) else { return false }
        return pdfPaper?.containsCanvasPoint(point) ?? true
    }
    #endif
    private let pageUndoManager = UndoManager()
    override var undoManager: UndoManager? { pageUndoManager }
}

// One pair of presentation layers per held selection. Split the original
// PencilKit strokes (including their ink, masks and transforms) just once.
// Neither the editable drawing nor its delegate changes during the drag.
@MainActor
private final class LassoPreview {
    let ticket: String
    private let origin: CGRect
    #if canImport(UIKit)
    private let paper = UIImageView()
    private let ink = UIImageView()
    private let originalAlpha: CGFloat
    #endif

    init?(_ drag: PencilLasso.Drag, viewport: LassoViewport, origin paperOrigin: CGPoint,
          canvas: PKCanvasView, surface: UIView) {
        let strokes = canvas.drawing.strokes
        guard drag.indices.allSatisfy(strokes.indices.contains) else { return nil }
        ticket = drag.ticket
        let zoom = viewport.scale
        // Let antialiased edges occupy the same fringe at every zoom.
        let liftedRect = drag.bounds.insetBy(dx: -2 / zoom, dy: -2 / zoom)
        origin = viewport.screen(liftedRect)
        #if canImport(UIKit)
        originalAlpha = canvas.alpha
        let selected = Set(drag.indices)
        let fixed = PKDrawing(strokes: strokes.indices.compactMap { selected.contains($0) ? nil : strokes[$0] })
        let lifted = PKDrawing(strokes: drag.indices.map { strokes[$0] })
        let visibleRect = CGRect(x: viewport.offset.x / zoom, y: viewport.offset.y / zoom,
                                 width: viewport.size.width / zoom, height: viewport.size.height / zoom)
        let scale = zoom * max(1, surface.traitCollection.displayScale)
        paper.frame = CGRect(origin: paperOrigin, size: viewport.size)
        paper.clipsToBounds = true
        paper.isUserInteractionEnabled = false
        surface.traitCollection.performAsCurrent {
            if !fixed.strokes.isEmpty { paper.image = fixed.image(from: visibleRect, scale: scale) }
            ink.image = lifted.image(from: liftedRect, scale: scale)
        }
        paper.addSubview(ink)
        surface.insertSubview(paper, belowSubview: canvas)
        canvas.alpha = 0
        #endif
    }

    func move(_ drag: PencilLasso.Drag, in viewport: LassoViewport) {
        #if canImport(UIKit)
        let a = viewport.screen(CGRect(origin: drag.anchor, size: .zero)).origin
        let k = drag.factor
        ink.frame = CGRect(x: a.x + (origin.minX - a.x) * k + drag.offset.width,
                           y: a.y + (origin.minY - a.y) * k + drag.offset.height,
                           width: origin.width * k, height: origin.height * k)
        #endif
    }

    func remove(from canvas: PKCanvasView?) {
        #if canImport(UIKit)
        paper.removeFromSuperview()
        canvas?.alpha = originalAlpha
        #endif
    }
}

// A restored erase can reuse a revision, but each staged edit has a new
// identity. A grant is local to one drawing, action and mounted canvas.
private struct HistoryGrant {
    let ticket = UUID().uuidString
    let edit: InkPages.Edit
    weak var canvas: PKCanvasView?
}

private enum EraserMode: String {
    case stroke, pixel

    var tool: PKEraserTool { self == .stroke ? PKEraserTool(.vector) : PKEraserTool(.bitmap) }

    func matches(_ installed: any PKTool) -> Bool {
        guard let eraser = installed as? PKEraserTool else { return false }
        return eraser.eraserType == (self == .stroke ? .vector : .bitmap)
    }
}

#if os(iOS)
// BEGIN PaperPeek
/// A noninteractive paper edge. Never snapshot, move or mask the live drawing.
@MainActor
private final class PaperPeek {
    private let sheet = CALayer()
    private let caption = CATextLayer()
    private let tab = CALayer()
    private let leaf = CAShapeLayer()
    private let spine = CALayer()
    private let oxide = CGColor(red: 0.57, green: 0.23, blue: 0.15, alpha: 1)
    private let chalk = CGColor(red: 1, green: 0.988, blue: 0.949, alpha: 1)

    init() {
        sheet.backgroundColor = CGColor(red: 0.985, green: 0.974, blue: 0.935, alpha: 1)
        sheet.borderColor = CGColor(red: 0.36, green: 0.46, blue: 0.41, alpha: 0.45)
        sheet.borderWidth = 1
        sheet.cornerRadius = 9
        sheet.shadowOpacity = 0.18
        sheet.shadowRadius = 7
        sheet.shadowOffset = .zero
        caption.foregroundColor = CGColor(red: 0.12, green: 0.32, blue: 0.28, alpha: 1)
        caption.fontSize = 15
        caption.alignmentMode = .center
        spine.backgroundColor = oxide
        tab.cornerRadius = 18
        tab.borderWidth = 1
        tab.borderColor = oxide
        leaf.lineWidth = 1.5
        leaf.lineJoin = .round
        leaf.fillColor = nil
        let path = CGMutablePath()
        path.addLines(between: [CGPoint(x: 1, y: 1), CGPoint(x: 10, y: 1), CGPoint(x: 15, y: 6),
                                CGPoint(x: 15, y: 19), CGPoint(x: 1, y: 19), CGPoint(x: 1, y: 1)])
        path.addLines(between: [CGPoint(x: 10, y: 1), CGPoint(x: 10, y: 6), CGPoint(x: 15, y: 6)])
        path.addLines(between: [CGPoint(x: 5, y: 12), CGPoint(x: 11, y: 12)])
        path.addLines(between: [CGPoint(x: 8, y: 9), CGPoint(x: 8, y: 15)])
        leaf.path = path
        sheet.addSublayer(spine)
        sheet.addSublayer(tab)
        sheet.addSublayer(leaf)
        sheet.addSublayer(caption)
    }

    func show(on layer: CALayer, leftEdge: Bool, width: CGFloat, title: String, creationReady: Bool? = nil,
              reduced: Bool, scale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        sheet.removeAllAnimations()
        if sheet.superlayer !== layer { layer.addSublayer(sheet) }
        let bounds = layer.bounds
        let reveal = min(reduced ? 104 : width, bounds.width * 0.4)
        let x = leftEdge ? bounds.minX : bounds.maxX - reveal
        sheet.frame = CGRect(x: x, y: bounds.minY + 5, width: reveal, height: max(0, bounds.height - 10))
        sheet.shadowPath = CGPath(roundedRect: sheet.bounds, cornerWidth: 9, cornerHeight: 9, transform: nil)
        sheet.opacity = 1
        caption.contentsScale = scale
        // The label straddles the seam. Even the first 8.5 pt of paper
        // can identify a new sheet, without resizing the canvas.
        for detail in [tab, spine, leaf] { detail.isHidden = creationReady == nil }
        sheet.backgroundColor = chalk
        if let ready = creationReady {
            let ink = ready ? chalk : oxide
            let x = min(-76, reveal - 164)
            let y = floor(sheet.bounds.height * 0.32)
            spine.frame = CGRect(x: 0, y: 10, width: 2, height: max(0, sheet.bounds.height - 20))
            tab.frame = CGRect(x: x, y: y - 18, width: 152, height: 36)
            tab.backgroundColor = ready ? oxide : chalk
            leaf.contentsScale = scale
            leaf.strokeColor = ink
            leaf.frame = CGRect(x: x + 13, y: y - 10, width: 16, height: 20)
            caption.foregroundColor = ink
            caption.string = ready ? "Release to add" : title
            caption.frame = CGRect(x: x + 31, y: y - 9, width: 113, height: 20)
        } else {
            caption.foregroundColor = CGColor(red: 0.12, green: 0.32, blue: 0.28, alpha: 1)
            caption.string = reveal < 78 ? (leftEdge ? "‹" : "›") : title
            caption.frame = CGRect(x: 0, y: sheet.bounds.midY - 10, width: reveal, height: 20)
        }
    }

    func dismiss(animated: Bool) {
        guard sheet.superlayer != nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if animated && sheet.opacity > 0 {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = sheet.opacity
            fade.toValue = 0
            fade.duration = 0.12
            sheet.opacity = 0
            sheet.add(fade, forKey: "return")
        } else {
            sheet.removeAllAnimations()
            sheet.removeFromSuperlayer()
        }
    }
}
// END PaperPeek
#endif

@MainActor
private final class InkSurface: UIView, PKCanvasViewDelegate {
    private let module: FolioInkModule
    private var canvas: PKCanvasView?

    #if os(iOS)
    private let peek = PaperPeek()
    // QuartzCore stores every CATransition under this reserved key.
    private static let motionKey = kCATransition
    private var turn: (page: UUID, visit: UUID, edge: CATransitionSubtype)?

    // Only a committed move can arm the next binding. A refresh, history
    // replacement or failed save must never look like a successful turn.
    func prepareTurn(from source: UUID, visit: UUID, to next: NotebookRoutes.Page) {
        turn = nil
        guard pageID == source, self.visit == visit, book == next.book,
              let from = next.order.firstIndex(of: source),
              let to = next.order.firstIndex(of: next.pageID), from != to else { return }
        turn = (next.pageID, next.session, to > from ? .fromRight : .fromLeft)
    }

    // Only the paper layer moves. The mounted target owns input immediately.
    private func presentPaper(from edge: CATransitionSubtype? = nil) {
        layer.removeAnimation(forKey: Self.motionKey)
        guard window != nil, !isHidden, !bounds.isEmpty, UIView.areAnimationsEnabled,
              !UIAccessibility.isReduceMotionEnabled, allowsTransition, drawingContactIdle else { return }
        let motion = CATransition()
        motion.type = edge == nil ? .fade : .push
        motion.subtype = edge
        motion.duration = edge == nil ? 0.13 : 0.235
        motion.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.75, 0.24, 1)
        layer.add(motion, forKey: Self.motionKey)
    }
    #endif
    #if canImport(UIKit) && canImport(PDFKit)
    private var paper: PDFPaper?
    fileprivate private(set) var underlay: NotebookUnderlay?

    // A tray changes the writing area's height. Freeze the visible page size
    // from before it opened. After a window resize, reopen Pages to remeasure.
    private var fullPaper: CGSize = .zero
    var copySize: CGSize? {
        guard !copyTray.isEmpty, fullPaper.width > 0, fullPaper.height > 0 else { return nil }
        return fullPaper
    }

    var organizerCanvas: PKCanvasView? { canvasMounted ? canvas : nil }

    var usesPDF: Bool {
        module.library?.fixedPages == true || pageID.flatMap { module.library?.mixedPDF(for: $0) } != nil
    }

    var pdfCanvas: PKCanvasView? { paper?.visible == true && canvasMounted ? canvas : nil }

    var idleForPageAction: Bool {
        guard let canvas, canvasMounted, allowsTransition, drawingContactIdle,
              !canvas.isDragging, !canvas.isZooming, !canvas.isZoomBouncing, !canvas.isDecelerating,
              fingerMode != "swipe", !(canvas.tool is PKLassoTool) else { return false }
        return canvas.gestureRecognizers?.compactMap { $0 as? DirectTurn }.contains { $0.tracking } != true
    }
    #endif
    var paperArea: CGRect {
        #if canImport(UIKit) && canImport(PDFKit)
        return paper?.area ?? .zero
        #else
        return .zero
        #endif
    }

    var paperFailed: Bool {
        #if canImport(UIKit) && canImport(PDFKit)
        if usesPDF, pageID != nil, module.owns(book: book, visit: visit) {
            return paper?.failed ?? true
        }
        #endif
        return false
    }

    var canvasMounted: Bool {
        #if canImport(UIKit) && canImport(PDFKit)
        if usesPDF && paper?.visible != true { return false }
        #endif
        guard !retired, let canvas, let pageID, pageID == requestedID, module.owns(book: book, visit: visit),
              module.selected(pageID) != nil else { return false }
        return canvas.window != nil && !isHidden && !canvas.isHidden
            && canvas.bounds.width > 0 && canvas.bounds.height > 0
    }
    private var paperBounds = CGRect.zero
    private var history = [String: HistoryGrant]()

    private func historyEdit(_ op: String) -> InkPages.Edit? {
        guard canvasMounted, let pageID, let page = module.selected(pageID), !page.pending,
              op == "undo" ? page.canUndo : page.canRedo else { return nil }
        return page.latest
    }

    func historyTicket(_ op: String) -> String {
        guard let edit = historyEdit(op) else { return "" }
        if let current = history[op], current.edit == edit, current.canvas === canvas { return current.ticket }
        let grant = HistoryGrant(edit: edit, canvas: canvas)
        history[op] = grant
        return grant.ticket
    }

    func ownsHistory(_ grant: HistoryGrant, for op: String) -> Bool {
        grant.canvas === canvas && grant.edit == historyEdit(op)
    }

    func takeHistory(_ op: String, ticket: String?) -> HistoryGrant? {
        guard let grant = history[op], grant.ticket == ticket, ownsHistory(grant, for: op) else { return nil }
        return history.removeValue(forKey: op)
    }

    // Eraser choice belongs to this paper visit only. History may replace
    // the canvas, but a different page or a cold writer starts in Stroke.
    private var eraser = EraserMode.stroke
    private var issuedEraserTicket: String?
    private var reportedEraser: EraserMode?

    var installedEraser: EraserMode? {
        guard canvasMounted, !toolNeedsUpdate, style["inkTool"] == "eraser",
              let canvas, eraser.matches(canvas.tool) else { return nil }
        return eraser
    }

    private var canChooseEraser: Bool {
        #if canImport(UIKit) && canImport(PDFKit)
        guard copyTray.isEmpty, !module.choosingPaper else { return false }
        #endif
        guard installedEraser != nil, allowsTransition, fingerMode != "swipe",
              let canvas, canvas.isUserInteractionEnabled, canvas.drawingGestureRecognizer.isEnabled,
              drawingContactIdle, !canvas.isDragging, !canvas.isDecelerating, !canvas.isZooming, !canvas.isZoomBouncing,
              canvas.gestureRecognizers?.allSatisfy({ $0.numberOfTouches == 0 &&
                  ($0 as? DirectTurn)?.tracking != true }) == true,
              let pageID, module.selected(pageID)?.pending == false else { return false }
        return true
    }

    func eraserTicket(idle: Bool) -> String {
        guard idle, canChooseEraser else {
            issuedEraserTicket = nil
            return ""
        }
        if let issuedEraserTicket { return issuedEraserTicket }
        let fresh = UUID().uuidString
        issuedEraserTicket = fresh
        return fresh
    }

    func switchEraser(_ request: [String: String], on page: NotebookRoutes.Page) -> Bool {
        let target: EraserMode = eraser == .stroke ? .pixel : .stroke
        guard let ticket = issuedEraserTicket, request == [
            "op": "eraserMode", "mode": target.rawValue, "ticket": ticket,
            "book": page.book.uuidString, "visit": page.session.uuidString,
            "page": page.pageID.uuidString, "revision": String(page.revision)
        ] else { return false }
        // Consume an exact request even on refusal. The same canvas may
        // become visible again without a new page, edit or props update.
        issuedEraserTicket = nil
        guard canChooseEraser, let canvas,
              let saved = module.selected(page.pageID), let drawing = try? decodeDrawing(saved.archive),
              canvas.drawing == drawing else { return false }
        let previous = canvas.tool
        canvas.tool = target.tool
        guard target.matches(canvas.tool) else {
            canvas.tool = previous
            if !eraser.matches(canvas.tool) { canvas.isUserInteractionEnabled = false }
            return false
        }
        eraser = target
        tool = canvas.tool
        reportedEraser = target
        return true
    }

    // Populated only by the Simulator branch of install(). This is a
    // property of one live canvas, never a persisted drawing preference.
    private weak var previewTurn: DirectTurn?
    private var fingerGeneration = UUID()
    var fingerMode: String {
        // A failed PDF has no live Draw action. Let the normal Library
        // recovery request through while keeping page and ink actions shut.
        guard !paperFailed, let turn = previewTurn, turn.view === canvas else { return "" }
        return turn.isEnabled ? "swipe" : "draw"
    }

    var fingerTicket: String {
        guard let turn = previewTurn, let canvas, turn.view === canvas, !turn.tracking,
              canvasMounted, canvas.isUserInteractionEnabled, allowsTransition, !toolNeedsUpdate,
              style["inkTool"] != "lasso", !(canvas.tool is PKLassoTool),
              !canvas.isDragging, !canvas.isDecelerating, !canvas.isZooming, !canvas.isZoomBouncing,
              turn.numberOfTouches == 0, canvas.drawingGestureRecognizer.numberOfTouches == 0,
              canvas.drawingGestureRecognizer.isEnabled != turn.isEnabled,
              canvas.drawingPolicy == (turn.isEnabled ? .pencilOnly : .anyInput),
              let pageID, let page = module.selected(pageID), !page.pending else { return "" }
        return fingerGeneration.uuidString
    }

    private func invalidateInputTickets() {
        if fitGrant != nil { fitGrant = nil; module.canvasChanged() }
        let hadEraser = canvas?.tool is PKEraserTool
        issuedEraserTicket = nil
        if previewTurn != nil { fingerGeneration = UUID() }
        if hadEraser || previewTurn != nil { module.canvasChanged() }
    }

    // Cancel the current turn and close admission to new touches until a
    // matching projection arrives. Keep the actual drawing and its owner.
    private func rejectPreviewBinding() {
        guard let previewTurn else { return }
        requestedID = nil
        previewTurn.cancelIfTracking()
        module.interruptTurn(self)
        fingerGeneration = UUID()
    }

    func switchFinger(to mode: String, ticket: String) -> Bool {
        guard !ticket.isEmpty, ticket == fingerTicket, let turn = previewTurn, let canvas,
              mode == (turn.isEnabled ? "draw" : "swipe"),
              let pageID, let page = module.selected(pageID),
              let saved = try? decodeDrawing(page.archive), canvas.drawing == saved else { return false }
        module.interruptTurn(self)
        fingerGeneration = UUID()
        issuedEraserTicket = nil
        if mode == "swipe" {
            canvas.drawingPolicy = .pencilOnly
            canvas.drawingGestureRecognizer.isEnabled = false
            if canvas.drawingPolicy == .pencilOnly && !canvas.drawingGestureRecognizer.isEnabled {
                turn.isEnabled = true
                if turn.isEnabled { return true }
            }
        }
        // A failed switch to Swipe also restores the original drawing policy.
        turn.isEnabled = false
        canvas.drawingPolicy = .anyInput
        canvas.drawingGestureRecognizer.isEnabled = true
        return mode == "draw" && canvas.drawingPolicy == .anyInput && canvas.drawingGestureRecognizer.isEnabled
    }

    // Never admit a page turn while the same finger can also draw.
    var supportsTurns: Bool {
        guard let canvas, canvas.drawingPolicy == .pencilOnly else { return false }
        if previewTurn != nil && !canvasMounted { return false }
        return canvas.gestureRecognizers?.contains { $0 is DirectTurn && $0.isEnabled } == true
    }

    // Ordinary notebooks use one drawing point per view point at fit.
    // PDFPaper owns its own cropped page geometry and zoom limits.
    private var ordinaryViewport: PaperViewport? {
        #if canImport(UIKit) && canImport(PDFKit)
        if usesPDF { return nil }
        #endif
        guard let pageID else { return nil }
        return PaperViewport(pageID: pageID, paper: bounds.size, size: bounds.size)
    }

    // Opening Pages can shrink the sheet below a valid pan. Keep the
    // pre-clamp measurement on this canvas only. Props and layout can
    // arrive in either order, so require both before restoring anything.
    private var sheetWindow = ""
    private(set) var copyTray = ""
    private var trayReturn: (frame: PaperViewport.Frame, sawTray: Bool, shown: CGPoint)?

    private func resizeOrdinaryCanvas() {
        guard let canvas, let pageID, ordinaryViewport != nil else { return }
        let old = paperBounds.size
        let idle = !canvas.isDragging && !canvas.isDecelerating && !canvas.isZooming &&
            !canvas.isZoomBouncing && drawingContactIdle && allowsTransition
        if let saved = trayReturn, !idle || old.width != bounds.width || canvas.zoomScale != saved.frame.scale {
            trayReturn = nil
        }
        if let saved = trayReturn, bounds.height >= saved.frame.size.height {
            trayReturn = nil
            if saved.sawTray && bounds.size == saved.frame.size {
                sizeOrdinaryCanvas(restoring: saved.frame)
                return
            }
        }
        if idle, trayReturn == nil, old.width == bounds.width, old.height > bounds.height,
           canvas.zoomScale > 1,
           let source = PaperViewport(pageID: pageID, paper: old, size: old),
           let live = source.measured(size: old, scale: canvas.zoomScale, offset: canvas.contentOffset) {
            trayReturn = (live.frame, !copyTray.isEmpty, canvas.contentOffset)
        }
        sizeOrdinaryCanvas()
        trayReturn?.shown = canvas.contentOffset
    }

    private func sizeOrdinaryCanvas(restoring frame: PaperViewport.Frame? = nil) {
        guard let canvas, var viewport = ordinaryViewport else { return }
        canvas.bounces = false
        canvas.bouncesZoom = false
        canvas.minimumZoomScale = viewport.fitScale
        canvas.maximumZoomScale = viewport.maximumScale
        if let frame { canvas.zoomScale = frame.scale }
        canvas.contentSize = CGSize(width: bounds.width * canvas.zoomScale,
                                    height: bounds.height * canvas.zoomScale)
        if let frame {
            canvas.contentOffset = frame.offset
        } else {
            // A smaller layout can leave the old pan beyond the new sheet.
            let token = viewport.begin()
            viewport.sample(token, scale: canvas.zoomScale, offset: canvas.contentOffset)
            canvas.contentOffset = viewport.frame.offset
        }
    }

    // A grant belongs to one live canvas and its last measured transform.
    // No pending request is replayed on a later layout or after a gesture.
    private var fitGrant: (ticket: String, page: NotebookRoutes.Page, frame: PaperViewport.Frame)?
    private var reportedFitAvailable = false

    private var fitSource: PaperViewport.Frame? {
        guard canvasMounted, allowsTransition, drawingContactIdle, !toolNeedsUpdate, fingerMode != "swipe",
              let canvas, canvas.bounds.size == bounds.size, canvas.isUserInteractionEnabled,
              !canvas.isDragging, !canvas.isDecelerating, !canvas.isZooming, !canvas.isZoomBouncing,
              canvas.gestureRecognizers?.allSatisfy({ $0.numberOfTouches == 0 &&
                  ($0 as? DirectTurn)?.tracking != true }) == true,
              let pageID, module.acceptsInk(on: pageID), module.selected(pageID)?.pending == false else { return nil }
        var viewport = ordinaryViewport
        #if canImport(UIKit) && canImport(PDFKit)
        guard copyTray.isEmpty, !module.choosingPaper else { return nil }
        if usesPDF { viewport = paper?.viewport }
        #endif
        guard let live = viewport?.measured(size: bounds.size, scale: canvas.zoomScale, offset: canvas.contentOffset),
              live.fittedForTurn(minimum: canvas.minimumZoomScale, content: canvas.contentSize) == nil else { return nil }
        return live.frame
    }

    func fitTicket(location: NotebookRoutes.Location?) -> String {
        guard case let .page(page)? = location, let frame = fitSource else {
            fitGrant = nil
            return ""
        }
        if let grant = fitGrant, grant.page == page, grant.frame == frame { return grant.ticket }
        let ticket = UUID().uuidString
        fitGrant = (ticket, page, frame)
        return ticket
    }

    func fit(_ packet: [String: String], on page: NotebookRoutes.Page) -> Bool {
        guard let grant = fitGrant, grant.page == page, packet == [
            "op": "fitPage", "ticket": grant.ticket, "book": page.book.uuidString,
            "page": page.pageID.uuidString, "visit": page.session.uuidString, "revision": String(page.revision)
        ] else { return false }
        fitGrant = nil
        defer { module.canvasChanged() }
        guard fitSource == grant.frame, let canvas, pageID == page.pageID,
              let saved = module.selected(page.pageID), let drawing = try? decodeDrawing(saved.archive),
              canvas.drawing == drawing else { return false }
        module.interruptTurn(self)
        #if canImport(UIKit) && canImport(PDFKit)
        if usesPDF {
            guard let paper, paper.resetToFit() else { return false }
            return self.canvas === canvas && canvasMounted && paper.fitted?.pageID == page.pageID
        }
        #endif
        guard let viewport = ordinaryViewport else { return false }
        trayReturn = nil
        sizeOrdinaryCanvas(restoring: viewport.frame)
        #if canImport(UIKit) && canImport(PDFKit)
        guard let underlay, underlay.matches(page), underlay.paintFit() else { return false }
        #endif
        guard self.canvas === canvas, canvasMounted, canvas.zoomScale == 1,
              canvas.contentOffset == .zero, canvas.adjustedContentInset == .zero,
              viewport.fittedForTurn(minimum: canvas.minimumZoomScale, content: canvas.contentSize) != nil else { return false }
        #if os(iOS)
        presentPaper()
        #endif
        return true
    }

    private func reportFit() {
        let frame = fitSource
        let available = frame != nil
        let expired = fitGrant != nil && fitGrant?.frame != frame
        if expired { fitGrant = nil }
        if expired || available != reportedFitAvailable {
            reportedFitAvailable = available
            module.canvasChanged()
        }
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        if scrollView === canvas { reportFit() }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if scrollView === canvas && !decelerate { reportFit() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        if scrollView === canvas { reportFit() }
    }

    func fittedViewport(_ id: UUID) -> PaperViewport? {
        guard supportsTurns, canvasMounted, drawingContactIdle, id == pageID, let canvas,
              previewTurn == nil || (fingerMode == "swipe" && !canvas.drawingGestureRecognizer.isEnabled),
              style["inkTool"] != "lasso", !(canvas.tool is PKLassoTool),
              canvas.bounds.size == bounds.size, !canvas.isZooming, !canvas.isZoomBouncing,
              !canvas.isDecelerating, !canvas.isDragging else { return nil }
        #if canImport(UIKit) && canImport(PDFKit)
        if usesPDF { return paper?.fitted }
        #endif
        // Use Fit's pixel-rounding tolerance for content size. The live
        // transform must still be at rest, with no zoom or displaced ink.
        guard canvas.zoomScale == 1, canvas.contentOffset == .zero,
              canvas.adjustedContentInset == .zero else { return nil }
        return ordinaryViewport?.fittedForTurn(minimum: canvas.minimumZoomScale, content: canvas.contentSize)
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        if scrollView === canvas {
            if let saved = trayReturn, scrollView.zoomScale != saved.frame.scale { trayReturn = nil }
            #if canImport(UIKit) && canImport(PDFKit)
            paper?.moved()
            underlay?.setNeedsDisplay()
            #endif
            module.interruptTurn(self)
            reportMountIfChanged()
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        if scrollView === canvas {
            // Ignore offsets generated by the layout itself. A new pan at
            // the settled tray size supersedes the old writing position.
            if let saved = trayReturn, bounds.size == paperBounds.size,
               scrollView.bounds.size == bounds.size, scrollView.contentOffset != saved.shown {
                trayReturn = nil
            }
            #if canImport(UIKit) && canImport(PDFKit)
            paper?.moved()
            underlay?.setNeedsDisplay()
            #endif
            module.interruptTurn(self)
            reportMountIfChanged()
        }
    }

    private(set) var peekOffset: CGFloat = 0
    private(set) var creationArmed: Bool?

    func showPeek(offset: CGFloat, title: String, creationReady: Bool?) {
        peekOffset = offset
        creationArmed = creationReady
        #if os(iOS)
        peek.show(on: layer, leftEdge: offset > 0, width: abs(offset), title: title, creationReady: creationReady,
                  reduced: UIAccessibility.isReduceMotionEnabled || !UIView.areAnimationsEnabled,
                  scale: traitCollection.displayScale)
        #endif
    }

    func clearPeek(animated: Bool = false) {
        peekOffset = 0
        creationArmed = nil
        #if os(iOS)
        peek.dismiss(animated: animated && UIView.areAnimationsEnabled && !UIAccessibility.isReduceMotionEnabled)
        #endif
    }

    // Observe rather than win recognition. Any lost sample, Pencil or
    // additional finger invalidates the gesture for the entire contact.
    private final class DirectTurn: UIGestureRecognizer {
        private weak var owner: InkSurface?
        private weak var finger: UITouch?
        private var held: NotebookRoutes.Swipe.Token?
        var tracking: Bool { held != nil || finger != nil }

        init(owner: InkSurface) {
            self.owner = owner
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            requiresExclusiveTouchType = false
        }

        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

        private func cancelTurn() {
            if let owner, view === owner.canvas {
                owner.module.interruptTurn(owner)
                if tracking { owner.invalidateInputTickets() }
            }
            finger = nil
            held = nil
            state = .failed
        }

        func cancelIfTracking() {
            if tracking { cancelTurn() }
        }

        private func onlyFinger(_ touches: Set<UITouch>, _ event: UIEvent) -> UITouch? {
            guard let owner, view === owner.canvas, touches.count == 1,
                  let touch = touches.first, touch.type == .direct,
                  let all = event.allTouches, all.count == 1, all.first === touch else { return nil }
            return touch
        }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard held == nil, let owner, let touch = onlyFinger(touches, event),
                  let token = owner.module.beginTurn(owner, at: touch.location(in: owner)) else {
                return cancelTurn()
            }
            finger = touch
            held = token
            owner.invalidateInputTickets()
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let owner, let finger, let held, onlyFinger(touches, event) === finger,
                  let contact = owner.module.contact(owner) else { return cancelTurn() }
            owner.module.showTurn(owner, held, at: finger.location(in: owner), contact: contact)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            // A duplicate end cannot revoke a release already on the queue.
            guard let token = held else { return }
            guard let owner, let finger, onlyFinger(touches, event) === finger else { return cancelTurn() }
            let point = finger.location(in: owner)
            held = nil
            self.finger = nil
            state = .failed
            owner.clearPeek(animated: true)
            owner.module.finishTurn(owner, token, at: point)
            owner.invalidateInputTickets()
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { cancelTurn() }

        override func reset() {
            if held != nil, let owner, view === owner.canvas {
                owner.module.interruptTurn(owner)
                owner.invalidateInputTickets()
            }
            finger = nil
            held = nil
            super.reset()
        }
    }

    var visibleStrokeCount: Int { canvasMounted ? canvas?.drawing.strokes.count ?? 0 : 0 }
    private var reportedMountedPage: UUID?
    private var reportedLassoViewport: LassoViewport?
    private var reportedPaperOrigin: CGPoint?
    private var preview: LassoPreview?
    private(set) var maskRefused = false
    private var protectedDrawing: PKDrawing?
    private var lassoEdit: InkPages.Edit?
    private var pageID: UUID?
    private var requestedID: UUID?
    private var book: UUID?
    private var visit: UUID?
    private var lastArchive: Data?
    private var retired = false
    private var usingTool = false
    private var erasing: Bool { usingTool && canvas?.tool is PKEraserTool }
    private var erase: InkPages.Erase?
    private var eraseStart: PKDrawing?
    private var settling = false
    private var settleGeneration = 0
    // Same selection request as Exact’s iOS host. UIKit owns availability
    // and suppression. No substitute sound, vibration or deferred delivery.
    func selectionFeedback() {
        guard !retired, window != nil, !isHidden, allowsTransition, drawingContactIdle else { return }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    var allowsTransition: Bool { !usingTool && !settling }
    // A touch can reach the canvas before the tool delegate begins. Turns and history
    // can replace the canvas, so check the recognizer on admission and on dequeue.
    var drawingContactIdle: Bool { canvas?.drawingGestureRecognizer.numberOfTouches == 0 }
    private var style: [String: String] = [:]
    private var toolNeedsUpdate = false
    private var tool: any PKTool = PKInkingTool(.pen, color: .black, width: 3)

    init(module: FolioInkModule) {
        self.module = module
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { trayReturn = nil }
        #if os(iOS)
        if window == nil {
            turn = nil
            layer.removeAnimation(forKey: Self.motionKey)
        }
        #endif
        #if canImport(UIKit) && canImport(PDFKit)
        paper?.setNeedsDisplay()
        #endif
        module.interruptTurn(self)
        invalidateInputTickets()
        reportMountIfChanged()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        #if canImport(UIKit) && canImport(PDFKit)
        if copyTray.isEmpty && !bounds.isEmpty { fullPaper = bounds.size }
        paper?.resize(to: bounds)
        underlay?.frame = bounds
        #endif
        if paperBounds != bounds {
            #if os(iOS)
            layer.removeAnimation(forKey: Self.motionKey)
            #endif
            if paperBounds.size != bounds.size { resizeOrdinaryCanvas() }
            paperBounds = bounds
            module.paperResized(self)
            module.interruptTurn(self)
        }
        reportMountIfChanged()
    }

    // A raw drawing contact can disappear without a tool callback. Resolve
    // only a deferred props change, before routing a new touch or returning
    // writer state. A refused mode command is never deferred.
    func finishToolChangeIfIdle() {
        guard toolNeedsUpdate, !usingTool, drawingContactIdle, canvasMounted,
              let pageID, module.acceptsInk(on: pageID) else { return }
        applyTool()
        updateInput()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        #if os(iOS)
        if event?.type == .touches {
            if peekOffset == 0 { clearPeek() }
            layer.removeAnimation(forKey: Self.motionKey)
        }
        #endif
        if toolNeedsUpdate && bounds.contains(point) { finishToolChangeIfIdle() }
        return super.hitTest(point, with: event)
    }

    var usingLasso: Bool { style["inkTool"] == "lasso" }

    private var lassoViewport: LassoViewport? {
        guard !retired, canvasMounted, allowsTransition, !toolNeedsUpdate, style["inkTool"] == "lasso",
              let canvas, canvas.tool is PKLassoTool, !canvas.isUserInteractionEnabled else { return nil }
        var offset = canvas.contentOffset
        var size = canvas.bounds.size
        #if canImport(UIKit) && canImport(PDFKit)
        if usesPDF {
            guard let rect = paper?.area, !rect.isEmpty else { return nil }
            offset.x += rect.minX
            offset.y += rect.minY
            size = rect.size
        }
        #endif
        let viewport = LassoViewport(offset: offset, size: size, scale: canvas.zoomScale)
        return viewport.valid ? viewport : nil
    }

    var lassoTarget: (canvas: PKCanvasView, viewport: LassoViewport)? {
        guard let viewport = lassoViewport, let canvas, let pageID,
              let snapshot = module.selected(pageID), !snapshot.pending,
              let drawing = try? decodeDrawing(snapshot.archive), canvas.drawing == drawing else { return nil }
        return (canvas, viewport)
    }

    private var dropping = false

    func holdDrop(_ ticket: String, path: String) {
        showDrag("\(ticket)/\(path)")
        dropping = preview?.ticket == ticket
    }

    private func showDrag(_ sample: String?) {
        if dropping && style["inkTool"] == "lasso" { return }
        guard let sample, !sample.isEmpty, let canvas, let viewport = lassoViewport,
              let drag = module.drag(sample, on: self, canvas: canvas, viewport: viewport) else {
            endDrag()
            return
        }
        if preview?.ticket != drag.ticket {
            endDrag()
            guard lassoTarget != nil else { return }
            preview = LassoPreview(drag, viewport: viewport, origin: paperArea.origin, canvas: canvas, surface: self)
        }
        preview?.move(drag, in: viewport)
    }

    func endDrag(matching ticket: String? = nil) {
        guard let preview, ticket == nil || ticket == preview.ticket else { return }
        dropping = false
        preview.remove(from: canvas)
        self.preview = nil
    }

    func renderLasso(_ archive: Data, edit: InkPages.Edit, on owner: PKCanvasView) throws {
        guard owner === canvas, edit.pageID == pageID else { throw LassoError.stale }
        let drawing = try decodeDrawing(archive)
        module.lassoEdits[edit.pageID] = edit
        lassoEdit = edit
        paintProtected(drawing, on: owner)
        endDrag()
    }

    // An accepted Lasso edit or a refused tool Begin supersedes late
    // whole-drawing callbacks until a new, admitted contact takes over.
    private func paintProtected(_ drawing: PKDrawing, on owner: PKCanvasView) {
        owner.delegate = nil
        owner.drawing = drawing
        protectedDrawing = owner.drawing
        lastArchive = owner.drawing.dataRepresentation()
        owner.delegate = self
    }

    private func reportMountIfChanged() {
        reportFit()
        let viewport = lassoViewport
        let origin = viewport == nil ? nil : paperArea.origin
        if viewport != reportedLassoViewport || origin != reportedPaperOrigin {
            endDrag()
            reportedLassoViewport = viewport
            reportedPaperOrigin = origin
            module.lassoChanged(self)
        }
        // The view can replace one attached canvas with another in a render pass.
        // Publish the new page even when attachment stayed true across the swap.
        let mountedPage = canvasMounted ? pageID : nil
        #if canImport(UIKit) && canImport(PDFKit)
        if mountedPage == nil { module.retireExport(self) }
        #endif
        let mode = installedEraser
        guard mountedPage != reportedMountedPage || mode != reportedEraser else { return }
        if mode == nil { issuedEraserTicket = nil }
        reportedEraser = mode
        reportedMountedPage = mountedPage
        module.canvasChanged()
    }

    func setProps(_ props: [String: String]) throws {
        guard !retired else { return }
        var sample: String?
        defer {
            reportMountIfChanged()
            showDrag(sample)
        }
        let nextBook = props["bookId"].flatMap(UUID.init(uuidString:))
        let nextVisit = props["visitId"].flatMap(UUID.init(uuidString:))
        guard module.owns(book: nextBook, visit: nextVisit) else {
            rejectPreviewBinding()
            updateInput()
            return
        }
        let reactivated = nextVisit != visit
        requestedID = props["pageId"].flatMap(UUID.init(uuidString:))
        guard let requestedID, let snapshot = module.selected(requestedID) else {
            rejectPreviewBinding()
            updateInput()
            return
        }

        let nextStyle = props.filter { ["inkTool", "penColor", "penWidth", "ruler"].contains($0.key) }
        if reactivated || requestedID != pageID { eraser = .stroke }
        if style != nextStyle || (nextStyle["inkTool"] == "eraser" && (reactivated || requestedID != pageID)) {
            if !reactivated, requestedID == pageID, fingerMode == "swipe" {
                rejectPreviewBinding()
                updateInput()
                return
            }
            invalidateInputTickets()
            let replacement = try Self.makeTool(nextStyle, eraser: eraser)
            module.interruptTurn(self)
            tool = replacement
            style = nextStyle
            toolNeedsUpdate = true
        }

        if reactivated || requestedID != pageID || canvas == nil {
            let drawing = try decodeDrawing(snapshot.archive)
            capture()
            book = nextBook
            visit = nextVisit
            install(drawing, pageID: requestedID)
            #if os(iOS)
            if let turn, turn.page == requestedID, turn.visit == nextVisit,
               canvasMounted, !usesPDF {
                presentPaper(from: turn.edge)
            }
            turn = nil
            #endif
        }

        module.attach(self)
        applyTool()
        updateInput()
        sample = props["lassoDrag"]
        let tray = props["pageTray"] ?? ""
        let window = props["sheetWindow"] ?? ""
        if window != sheetWindow { trayReturn = nil }
        if !tray.isEmpty { trayReturn?.sawTray = true }
        if tray != copyTray || window != sheetWindow {
            #if canImport(UIKit) && canImport(PDFKit)
            issuedEraserTicket = nil
            module.retireInsertion(self)
            if tray.isEmpty { fullPaper = bounds.size }
            else if window != sheetWindow { fullPaper = .zero }
            #endif
            copyTray = tray
            sheetWindow = window
            #if canImport(UIKit) && canImport(PDFKit)
            reportFit()
            if module.library?.fixedPages == false { module.trayChanged(self) }
            #endif
        }
        #if canImport(UIKit) && canImport(PDFKit)
        module.measurePages(props, on: self)
        #endif
    }

    func updateInput(alreadyCaptured: Bool = false) {
        let acceptsInput = !retired && module.owns(book: book, visit: visit) && pageID.map { module.acceptsInk(on: $0) } == true && pageID == requestedID
        if !acceptsInput {
            issuedEraserTicket = nil
            if !dropping { endDrag() }
            // Capture a late Pen sample before disconnecting. capture() rejects
            // an unfinished erase, even during a deferred switch back to Pen.
            if !alreadyCaptured { capture() }
            // A temporary lock alone leaves an idle Eraser on its current page.
            if let pageID, canvas?.tool is PKEraserTool || erase != nil,
               erasing || module.selected(pageID) == nil {
                disconnectCanvas()
            }
            canvas?.resignFirstResponder()
        } else if canvas == nil, !retired, let pageID, let snapshot = module.selected(pageID),
                  let drawing = try? decodeDrawing(snapshot.archive) {
            // A → B → A can finish before the host sends any new props.
            install(drawing, pageID: pageID)
        }
        #if canImport(UIKit) && canImport(PDFKit)
        if paper != nil && !module.owns(book: book, visit: visit) { disconnectCanvas() }
        #endif
        // Finish an admitted contact, then require the next tool to match.
        if let canvas {
            canvas.isUserInteractionEnabled = acceptsInput && !paperFailed && (usingTool || readyForStroke(canvas))
        }
        #if canImport(UIKit) && canImport(PDFKit)
        if let paper, !paper.visible, canvas?.isHidden == true { canvas?.isUserInteractionEnabled = false }
        #endif
        // History installs a fresh canvas without a setProps pass. Publish
        // its final input owner too, so leaving Lasso retires that ticket.
        reportMountIfChanged()
    }

    @discardableResult
    func retire() -> Bool {
        guard !retired else { return false }
        let previous = lastArchive
        // Only the current binding can submit a final drawing. A confirmed
        // return to Library has already captured and verified its revision.
        capture()
        retired = true
        disconnectCanvas()
        return previous != lastArchive
    }

    func reloadSelectedDrawing() {
        guard let pageID, let snapshot = module.selected(pageID),
              let drawing = try? decodeDrawing(snapshot.archive) else { return }
        replaceDrawing(drawing, pageID: pageID)
    }

    func detach() {
        retire()
        module.detach(self)
    }

    func replaceDrawing(_ drawing: PKDrawing, pageID: UUID) {
        guard self.pageID == pageID else { return }
        // A history edit replaces the canvas on the same page. Never
        // transfer its measured transform to a new page or visit.
        let frame = canvas.flatMap {
            ordinaryViewport?.measured(size: $0.bounds.size, scale: $0.zoomScale, offset: $0.contentOffset)?.frame
        }
        install(drawing, pageID: pageID, restoring: frame)
        updateInput()
    }

    private func disconnectCanvas() {
        trayReturn = nil
        #if os(iOS)
        layer.removeAnimation(forKey: Self.motionKey)
        #endif
        endDrag()
        module.interruptTurn(self)
        let old = canvas
        #if canImport(UIKit) && canImport(PDFKit)
        module.retireExport(self)
        paper?.detach()
        paper = nil
        if let underlay {
            module.dismissPaper(self, departing: true)
            underlay.removeFromSuperview()
            self.underlay = nil
        }
        #endif
        history.removeAll()
        fitGrant = nil
        issuedEraserTicket = nil
        previewTurn = nil
        maskRefused = false
        protectedDrawing = nil
        canvas = nil
        erase = nil
        eraseStart = nil
        usingTool = false
        settling = false
        settleGeneration += 1
        old?.delegate = nil
        old?.isUserInteractionEnabled = false
        old?.removeFromSuperview()
    }

    private func install(_ drawing: PKDrawing, pageID: UUID, restoring frame: PaperViewport.Frame? = nil) {
        #if canImport(UIKit) && canImport(PDFKit)
        let previous = paper?.preserved(page: pageID, visit: visit)
        #endif
        disconnectCanvas()
        let next = InkCanvas(frame: bounds)
        next.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        next.backgroundColor = .clear
        #if targetEnvironment(simulator)
        next.drawingPolicy = .anyInput
        let turn = DirectTurn(owner: self)
        turn.isEnabled = false
        next.addGestureRecognizer(turn)
        previewTurn = turn
        fingerGeneration = UUID()
        #else
        next.drawingPolicy = .pencilOnly
        next.addGestureRecognizer(DirectTurn(owner: self))
        #endif
        next.tool = tool
        #if os(iOS)
        next.isRulerActive = tool is PKInkingTool && style["ruler"] == "on"
        #endif
        next.drawing = drawing
        // A canvas installed directly into Lasso has no prior Pen input.
        lassoEdit = module.lassoEdits[pageID]
        if tool is PKLassoTool { protectedDrawing = next.drawing }
        lastArchive = next.drawing.dataRepresentation()
        canvas = next
        self.pageID = pageID
        #if canImport(UIKit) && canImport(PDFKit)
        if usesPDF {
            next.isHidden = true
            next.isUserInteractionEnabled = false
            if let renderer = module.library?.background ?? module.library?.mixedBackground(for: pageID), let book, let visit,
               let view = PDFPaper(renderer: renderer, book: book, page: pageID, visit: visit,
                                   canvas: next, previous: previous) {
                paper = view
                next.pdfPaper = view
                view.onChange = { [weak self, weak view] in
                    guard let self, let view, self.paper === view, !self.retired else { return }
                    self.updateInput()
                    self.module.canvasChanged()
                }
                addSubview(view)
                view.resize(to: bounds)
            } else {
                module.canvasChanged()
            }
        } else if let book, let visit {
            let view = NotebookUnderlay(canvas: next, book: book, visit: visit, page: pageID)
            underlay = view
            addSubview(view)
        }
        #endif
        sizeOrdinaryCanvas(restoring: frame)
        next.delegate = self
        addSubview(next)
        reportMountIfChanged()
        toolNeedsUpdate = false
    }

    private func readyForStroke(_ owner: PKCanvasView) -> Bool {
        guard !toolNeedsUpdate else { return false }
        if let ink = tool as? PKInkingTool { return (owner.tool as? PKInkingTool) == ink }
        return tool is PKEraserTool && eraser.matches(owner.tool)
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        guard canvasView === canvas, !usingTool, !(canvasView.tool is PKLassoTool), fingerMode != "swipe" else { return }
        invalidateInputTickets()
        // A touch routed before a props change can still deliver Begin.
        // Refuse it before acquiring an erase or accepting any new ink.
        if !readyForStroke(canvasView) {
            canvasView.isUserInteractionEnabled = false
            if settling && erase != nil { capture() }
            guard let lastArchive, let saved = try? decodeDrawing(lastArchive) else {
                disconnectCanvas()
                return
            }
            protectedDrawing = saved
            if canvasView.drawing != saved { paintProtected(saved, on: canvasView) }
            return
        }
        if let saved = protectedDrawing {
            guard !retired, canvasMounted, canvasView.isUserInteractionEnabled,
                  let pageID, module.acceptsInk(on: pageID) else { return }
            if canvasView.drawing != saved { paintProtected(saved, on: canvasView) }
            protectedDrawing = nil
        }
        if erase != nil { capture() }
        erase = nil
        eraseStart = nil
        module.interruptTurn(self)
        usingTool = true
        #if canImport(UIKit) && canImport(PDFKit)
        if underlay != nil { module.dismissPaper(self) }
        #endif
        // Begin itself may arrive after replacement or while input is locked.
        if erasing {
            guard !retired, canvasView.isUserInteractionEnabled, let pageID else {
                disconnectCanvas()
                return
            }
            erase = module.beginErase(on: pageID)
            if let erase { eraseStart = try? decodeDrawing(erase.original) }
        }
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard canvasView === canvas, !usingTool else { return }
        if !dropping { endDrag() }
        capture()
        if protectedDrawing == nil { settleStroke() }
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        guard canvasView === canvas else { return }
        guard protectedDrawing == nil else {
            finishToolChangeIfIdle()
            return
        }
        usingTool = false
        // Read the erase on the existing queued pass. A later restoration
        // can still retract it until a new contact or canvas takes over.
        if erase == nil { capture() }
        settleStroke()
        applyTool()
        if toolNeedsUpdate || canvasView.tool is PKLassoTool || canvasView.tool is PKEraserTool || tool is PKEraserTool { updateInput() }
    }

    private func settleStroke() {
        settleGeneration += 1
        let generation = settleGeneration
        settling = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.settleGeneration == generation, !self.usingTool else { return }
            self.capture()
            self.settling = false
            self.invalidateInputTickets()
            self.reportMountIfChanged()
        }
    }

    func capture() {
        guard !retired, !erasing, let canvas, let pageID,
              module.canCapture(self, book: book, visit: visit, page: pageID),
              lassoEdit == module.lassoEdits[pageID] else { return }
        let drawing = canvas.drawing
        if let protectedDrawing {
            if drawing != protectedDrawing { paintProtected(protectedDrawing, on: canvas) }
            return
        }
        var archive = drawing.dataRepresentation()
        #if canImport(UIKit)
        // PencilKit can re-encode the same drawing. Preserve the page's
        // original archive when the drawing itself has been restored.
        if let erase, drawing == eraseStart { archive = erase.original }
        #endif
        guard PencilLasso.masksSurvive(drawing.strokes, in: archive) else {
            guard let snapshot = module.selected(pageID), let prior = try? decodeDrawing(snapshot.archive) else {
                disconnectCanvas()
                return
            }
            paintProtected(prior, on: canvas)
            maskRefused = true
            module.canvasChanged()
            return
        }
        guard archive != lastArchive else { return }
        maskRefused = false
        lastArchive = archive
        module.edited(archive, pageID: pageID, erase: erase)
    }

    private func applyTool() {
        // Even a rapid A → B → A must wait for the recognizer to release
        // its touch. The final props alone cannot acknowledge that handoff.
        guard !usingTool, toolNeedsUpdate, let canvas, drawingContactIdle else { return }
        toolNeedsUpdate = false
        canvas.tool = tool
        #if os(iOS)
        canvas.isRulerActive = tool is PKInkingTool && style["ruler"] == "on"
        #endif
    }

    private static func makeTool(_ props: [String: String], eraser: EraserMode) throws -> any PKTool {
        let kind = props["inkTool"] ?? "pen"
        switch kind {
        case "eraser": return eraser.tool
        case "lasso": return PKLassoTool()
        case "pen", "pencil", "marker":
            guard let rgb = PenSettings.rgb(props["penColor"] ?? PenSettings.initial.color),
                  let size = Double(props["penWidth"] ?? "2.5"), (0.5...(kind == "marker" ? 19 : kind == "pencil" ? 14 : 12)).contains(size) else {
                throw ExactNativeRefusal("Invalid Folio ink color or width.")
            }
            let color = UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                                green: CGFloat((rgb >> 8) & 255) / 255,
                                blue: CGFloat(rgb & 255) / 255, alpha: 1)
            let ink: PKInkingTool.InkType = kind == "pen" ? .pen : kind == "pencil" ? .pencil : .marker
            let allowed = ink.validWidthRange
            let width = min(max(CGFloat(size), allowed.lowerBound), allowed.upperBound)
            return PKInkingTool(ink, color: color, width: width)
        default:
            throw ExactNativeRefusal("Unknown Folio ink tool.")
        }
    }
}
#else
let exactModule: ExactModule.Type = ExactModule.self
#endif
