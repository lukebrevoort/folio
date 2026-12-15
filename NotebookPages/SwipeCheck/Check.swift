import Foundation
import FolioStorage
import FolioLibrary
import NotebookPages

private struct Edit: PageSwipeEdit, CatalogSwipeEdit {
    let notebookID, pageID, session: UUID
    let identity = UUID()
}

private func check(_ ok: Bool, line: UInt = #line) {
    precondition(ok, "catalog swipe assertion at line \(line)")
}

private func reject<T>(_ error: PageCreationError, _ action: @autoclosure () async throws -> T,
                       line: UInt = #line) async throws {
    do {
        _ = try await action()
        preconditionFailure("accepted at line \(line)")
    } catch let found as PageCreationError {
        check(found == error, line: line)
    }
}

private func file(_ root: URL, _ ticket: PageCreation) -> URL {
    root.appendingPathComponent("folio-library/\(ticket.notebookID)/\(ticket.pageID).folio-page")
}

// Stored only by the test, outside the app data directory.
private struct Witness: Codable {
    let neighbor, source, peer, blank: PageCreation
    let beforeNeighbor, afterSave, beforePeer, initialBlank: Data
    var order: [UUID] { [neighbor.pageID, source.pageID] }
}

@main @MainActor
private enum Check {
    typealias Visit = NotebookPages.Visit
    typealias Swipe = PageSwipe<Edit>

    static func main() async throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[2])
        let witness = root.appendingPathExtension("json")
        let pages = try NotebookPages(appData: root)
        switch args[1] {
        case "clean":
            try await cleanAppend(pages)
        case "seed", "interrupt":
            let facts = try await exercise(pages, root, interrupt: args[1] == "interrupt")
            try JSONEncoder().encode(facts).write(to: witness)
        case "recover", "verify":
            let facts = try JSONDecoder().decode(Witness.self, from: Data(contentsOf: witness))
            try await reopen(pages, root, facts, recover: args[1] == "recover")
        default: preconditionFailure()
        }
    }

    static func cleanAppend(_ pages: NotebookPages) async throws {
        let book = try await pages.apply(.create(.notebook, title: "Clean", parentID: nil)).itemID
        let first = try await pages.reserve(in: book)
        _ = try await pages.finish(first, initialArchive: Data([7]))
        let id = first.pageID
        let visit = try await pages.openVisit(in: book, pageID: id, order: [id])
        // Keep every other field valid. A stale edit can have identical bytes and the correct disk revision.
        let original = Edit(notebookID: book, pageID: id, session: visit.id)
        let replacement = Edit(notebookID: book, pageID: id, session: visit.id)
        let waiting = try await pages.requestBlank(in: visit, after: id, edit: original, revision: 0, needsSave: true)
        let save = try await visit.store.prepare(page: id, ink: Data([7]))
        check(try await visit.store.commit(save))
        try await reject(.staleCreation, try await pages.publishBlank(waiting, in: visit, savedEdit: replacement,
                                                                      savedRevision: save.revision))
        let turn = try await pages.requestBlank(in: visit, after: id, edit: original,
                                                revision: save.revision, needsSave: false)
        check(try await pages.lastCreation() == first)
        let published = try await pages.publishBlank(turn, in: visit, savedEdit: original, savedRevision: save.revision)
        check(published.ticket != first && published.order == [id, published.ticket.pageID])
        let next = try await pages.openVisit(in: book, pageID: published.ticket.pageID, order: published.order)
        let stale = try await pages.requestBlank(in: next, after: next.pageID, edit: Optional<Edit>.none,
                                                 revision: 0, needsSave: false)
        _ = try await pages.apply(.reorderPage(id, notebookID: book, toIndex: 1))
        _ = try await pages.apply(.reorderPage(id, notebookID: book, toIndex: 0))
        try await reject(.staleCreation, try await pages.publishBlank(stale, in: next, savedEdit: nil, savedRevision: 0))
        check(try await pages.lastCreation() == published.ticket)
        print("PASS clean first page, new acknowledgment, reorder reversal rejected")
    }

    static func exercise(_ pages: NotebookPages, _ root: URL, interrupt: Bool) async throws -> Witness {
        let book = try await pages.apply(.create(.notebook, title: "Field notes", parentID: nil)).itemID
        let folder = try await pages.apply(.create(.folder, title: "Studio", parentID: nil)).itemID
        let other = try await pages.apply(.create(.notebook, title: "Field notes", parentID: folder)).itemID
        let neighbor = try await pages.reserve(in: book)
        try await reject(.staleCreation, try await pages.openVisit(in: book, pageID: neighbor.pageID, order: []))
        _ = try await pages.finish(neighbor, initialArchive: Data([11]))
        let peer = try await pages.reserve(in: other)
        _ = try await pages.finish(peer, initialArchive: Data([44]))
        let beforePeer = try Data(contentsOf: file(root, peer))
        let beforeNeighbor = try Data(contentsOf: file(root, neighbor))
        let first = try await pages.openVisit(in: other, pageID: peer.pageID, order: [peer.pageID])
        try await reject(.staleCreation, try await pages.recoverBlank(peer, in: first,
                                                                     following: first.order, savedRevision: 0))
        try await pages.detach(first)
        let source = try await pages.reserve(in: book)
        _ = try await pages.finish(source, initialArchive: Data([22]))
        let id = source.pageID
        let order = [neighbor.pageID, id]
        let receipt = root.appendingPathComponent("folio-library/last-creation.plist")
        let catalog = root.appendingPathComponent("folio-library/folio-library.plist")
        let priorReceipt = try Data(contentsOf: receipt)
        let priorCatalog = try Data(contentsOf: catalog)
        try await reject(.staleCreation, try await pages.openVisit(in: other, pageID: id, order: order))
        let old = try await pages.openVisit(in: book, pageID: id, order: order)
        let retired = try await pages.requestBlank(in: old, after: id, edit: Optional<Edit>.none,
                                                  revision: 0, needsSave: false)
        try await pages.detach(old)
        let sibling = try await pages.openVisit(in: other, pageID: peer.pageID, order: [peer.pageID])
        try await reject(.staleCreation, try await pages.publishBlank(retired, in: sibling, savedEdit: nil, savedRevision: 0))
        try await pages.detach(sibling)
        let visit = try await pages.openVisit(in: book, pageID: id, order: order)
        check(visit.id != old.id && visit.store === old.store)
        do {
            _ = try PageStore(directory: file(root, source).deletingLastPathComponent())
            preconditionFailure("accepted competing writer")
        } catch PageStoreError.alreadyOpen {}
        let edit = Edit(notebookID: book, pageID: id, session: visit.id)
        let wrong = Edit(notebookID: other, pageID: id, session: visit.id)
        let stale = Edit(notebookID: book, pageID: id, session: old.id)
        let otherPage = Edit(notebookID: book, pageID: neighbor.pageID, session: visit.id)
        for invalid in [wrong, stale, otherPage] {
            try await reject(.staleCreation, try await pages.requestBlank(in: visit, after: id, edit: invalid,
                                                                         revision: 0, needsSave: true))
        }
        try await reject(.staleCreation, try await pages.requestBlank(in: visit, after: neighbor.pageID, edit: edit,
                                                                     revision: 0, needsSave: true))
        let size = CGSize(width: 800, height: 1000)
        let swipe = Swipe(allowCreation: true)
        var context = Swipe.Context(session: visit.id, pages: order,
            viewport: PaperViewport(pageID: id, paper: size, size: size)!, ink: .needsCommit(edit),
            pencilIdle: true, navigationIdle: true, horizontalPanRoom: 0)
        let start = CGPoint(x: 400, y: 500), end = CGPoint(x: 320, y: 500)
        func release() -> Swipe.Token {
            let token = swipe.begin(at: start, singleDirectFinger: true, in: context)!
            check(swipe.release(token, at: end, singleDirectFinger: true, in: context) == .requestCommit(edit))
            return token
        }
        func request() async throws -> NotebookPages.BlankRequest<Edit> {
            try await pages.requestBlank(in: visit, after: id, edit: edit, revision: 0, needsSave: true)
        }
        let failed = release(), refused = try await request()
        let save = try await visit.store.prepare(page: id, ink: Data([22, 33]))
        let fm = FileManager.default
        let original = file(root, source), heldSource = root.appendingPathComponent("held-source")
        let sourceBytes = try Data(contentsOf: original)
        try fm.moveItem(at: original, to: heldSource)
        try fm.createDirectory(at: original, withIntermediateDirectories: false)
        do {
            _ = try await visit.store.commit(save)
            preconditionFailure("write failure control did not fail")
        } catch is CocoaError {}
        try fm.removeItem(at: original)
        try fm.moveItem(at: heldSource, to: original)
        check(swipe.complete(failed, committed: nil, in: context) == .refuse)
        try await reject(.staleCreation, try await pages.publishBlank(refused, in: visit, savedEdit: edit, savedRevision: nil))
        check(try Data(contentsOf: receipt) == priorReceipt && Data(contentsOf: catalog) == priorCatalog)
        let samePage = Edit(notebookID: book, pageID: id, session: visit.id)
        for invalid in [samePage, stale, wrong, otherPage] {
            let q = try await request()
            try await reject(.staleCreation, try await pages.publishBlank(q, in: visit, savedEdit: invalid, savedRevision: 1))
        }
        for rev: UInt64 in [0, 1] {
            let q = try await request()
            try await reject(.staleCreation, try await pages.publishBlank(q, in: visit, savedEdit: edit, savedRevision: rev))
        }
        check(try Data(contentsOf: receipt) == priorReceipt && Data(contentsOf: catalog) == priorCatalog)
        check(try await visit.store.pageIDs().count == 2)
        check(try Data(contentsOf: original) == sourceBytes)
        let abandoned = try await pages.requestBlank(in: visit, after: id, edit: Optional<Edit>.none,
                                                      revision: 0, needsSave: false)
        let cancelled = Task { @MainActor in
            do {
                _ = try await pages.publishBlank(abandoned, in: visit, savedEdit: nil, savedRevision: 0)
                preconditionFailure("cancelled request")
            } catch is CancellationError {}
        }
        cancelled.cancel()
        try await cancelled.value
        let fresh = release(), accepted = try await request()
        try await reject(.staleCreation, try await pages.publishBlank(retired, in: visit, savedEdit: nil, savedRevision: 0))
        try await reject(.staleCreation, try await pages.publishBlank(refused, in: visit, savedEdit: edit, savedRevision: 1))
        for _ in 0..<64 {
            check(swipe.begin(at: start, singleDirectFinger: true, in: context) == nil)
            check(swipe.release(fresh, at: end, singleDirectFinger: true, in: context) == .refuse)
            try await reject(.busy, try await request())
        }
        check(try await visit.store.commit(save))
        let afterSave = try Data(contentsOf: file(root, source))
        context.ink = .saved(edit)
        check(swipe.complete(fresh, committed: edit, in: context) == .requestCreation(after: id, token: fresh))
        check(try Data(contentsOf: receipt) == priorReceipt)
        let blank: PageCreation
        if interrupt {
            let held = root.appendingPathComponent("held-catalog")
            try fm.moveItem(at: catalog, to: held)
            try fm.createDirectory(at: catalog, withIntermediateDirectories: false)
            do {
                _ = try await pages.publishBlank(accepted, in: visit, savedEdit: edit, savedRevision: save.revision)
                preconditionFailure("publication unexpectedly succeeded")
            } catch LibraryError.writeFailed {}
            try fm.removeItem(at: catalog)
            try fm.moveItem(at: held, to: catalog)
            check(try Data(contentsOf: catalog) == priorCatalog)
            blank = try await pages.lastCreation()!
            let retry = try await pages.requestBlank(in: visit, after: id, edit: edit, revision: save.revision, needsSave: false)
            try await reject(.busy, try await pages.publishBlank(retry, in: visit, savedEdit: edit, savedRevision: save.revision))
            check(try await pages.lastCreation() == blank)
        } else {
            let winners = try await withThrowingTaskGroup(of: NotebookPages.PublishedBlank?.self) { group in
                for _ in 0..<64 {
                    group.addTask {
                        do { return try await pages.publishBlank(accepted, in: visit, savedEdit: edit, savedRevision: save.revision) }
                        catch PageCreationError.staleCreation { return nil }
                    }
                }
                var found = [NotebookPages.PublishedBlank]()
                for try await result in group { if let result { found.append(result) } }
                return found
            }
            check(winners.count == 1)
            blank = winners[0].ticket
            check(winners[0].visitID == visit.id && winners[0].order == order + [blank.pageID])
            swipe.finishCreation(fresh, published: true)
        }
        check(blank.notebookID == book && !order.contains(blank.pageID))
        let record = try await visit.store.load(blank.pageID)
        check(record.revision == 0 && record.ink.isEmpty)
        print(interrupt ? "PASS interrupted after archive, no replacement reservation" :
                          "PASS same store, refusal, stale identities, 64 overlaps and 64 replies, one blank")
        return Witness(neighbor: neighbor, source: source, peer: peer, blank: blank, beforeNeighbor: beforeNeighbor,
                       afterSave: afterSave, beforePeer: beforePeer, initialBlank: try Data(contentsOf: file(root, blank)))
    }

    static func reopen(_ pages: NotebookPages, _ root: URL, _ w: Witness, recover: Bool) async throws {
        let book = w.source.notebookID
        let ids = w.order + [w.blank.pageID]
        check(try await pages.lastCreation() == w.blank)
        if recover {
            let visit = try await pages.openVisit(in: book, pageID: w.source.pageID, order: w.order)
            for other in [w.peer, w.source, w.neighbor] {
                try await reject(.staleCreation, try await pages.recoverBlank(other, in: visit, following: w.order,
                                                                            savedRevision: 1))
            }
            try await reject(.staleCreation, try await pages.recoverBlank(w.blank, in: visit,
                                                                        following: [w.source.pageID], savedRevision: 1))
            try await reject(.staleCreation, try await pages.recoverBlank(w.blank, in: visit,
                                                                        following: w.order, savedRevision: 2))
            let result = try await pages.recoverBlank(w.blank, in: visit, following: w.order, savedRevision: 1)
            check(result.ticket == w.blank && result.visitID == visit.id && result.order == ids)
        }
        let snapshot = await pages.snapshot()
        check(snapshot.items.first(where: { $0.id == book })?.pageIDs == ids)
        check(snapshot.items.first(where: { $0.id == w.peer.notebookID })?.pageIDs == [w.peer.pageID])
        let final = try await pages.openVisit(in: book, pageID: w.blank.pageID, order: ids)
        try await reject(.staleCreation, try await pages.recoverBlank(w.blank, in: final, following: ids, savedRevision: 0))
        let loaded = try await final.store.load(w.source.pageID)
        check(loaded.ink == Data([22, 33]) && loaded.revision == 1)
        check(try await final.store.pageIDs().count == 3)
        check(try Data(contentsOf: file(root, w.neighbor)) == w.beforeNeighbor)
        check(try Data(contentsOf: file(root, w.peer)) == w.beforePeer)
        check(try Data(contentsOf: file(root, w.source)) == w.afterSave)
        check(try Data(contentsOf: file(root, w.blank)) == w.initialBlank)
        print(recover ? "PASS new process finished only the original unpublished blank" :
                        "PASS fresh process exact order, blank, source, neighbor and same-title peer")
    }
}
