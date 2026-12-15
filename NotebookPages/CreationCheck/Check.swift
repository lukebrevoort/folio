import Foundation
import FolioLibrary
import FolioStorage
import NotebookPages

private func check(_ pass: Bool, _ message: String = "unexpected result", line: UInt = #line) {
    if !pass { fatalError("line \(line): \(message)") }
}

private func rejects<E: Error & Equatable>(_ expected: E, _ operation: () async throws -> Void,
                                            line: UInt = #line) async throws {
    do {
        try await operation()
        fatalError("line \(line): accepted \(expected)")
    } catch let actual as E {
        check(actual == expected, "expected \(expected), got \(actual)", line: line)
    }
}

@main
enum Check {
    static let fm = FileManager.default
    static let phase = CommandLine.arguments[1]
    static let proof = URL(fileURLWithPath: CommandLine.arguments[2])
    static let app = proof.appendingPathComponent("app")
    static let library = app.appendingPathComponent("folio-library")
    static let name = "Field notes"

    static func file(_ ticket: PageCreation) -> URL {
        library.appendingPathComponent(ticket.notebookID.uuidString)
            .appendingPathComponent(ticket.pageID.uuidString + ".folio-page")
    }

    static func contents(_ dir: URL) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for path in try fm.subpathsOfDirectory(atPath: dir.path) {
            let url = dir.appendingPathComponent(path)
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                files[path] = try Data(contentsOf: url)
            }
        }
        return files
    }

    // Expected IDs and bytes live outside app data. They are never a source of catalog rows.
    static func witness(_ label: String) -> URL { proof.appendingPathComponent(label) }
    static func prior(_ label: String) throws -> PageCreation {
        try PropertyListDecoder().decode(PageCreation.self, from: Data(contentsOf: witness(label)))
    }

    static func main() async throws {
        if phase == "ink" {
            // Separate editing process. No catalog publisher or other page writer is open.
            let receipt = try Data(contentsOf: library.appendingPathComponent("last-creation.plist"))
            let a = try PropertyListDecoder().decode(PageCreation.self, from: receipt)
            check(try a == prior("a"))
            let store = try PageStore(directory: file(a).deletingLastPathComponent())
            let save = try await store.prepare(page: a.pageID, ink: Data([71, 4, 5, 9]))
            check(try await store.commit(save))
            check(try await store.load(a.pageID).revision == 1)
            try Data(contentsOf: file(a)).write(to: witness("edited"))
            print("PASS ink | saved synthetic revision 1 in A")
            return
        }
        if phase == "fresh" { check(!fm.fileExists(atPath: app.path)) }
        let pages = try NotebookPages(appData: app)
        let creator = CatalogCreation(pages: pages)
        let shown = await pages.snapshot()
        if phase == "fresh" {
            check(shown.items.isEmpty)
            let a = try await creator.create(.notebook, title: name, in: [], expecting: shown)
            guard let first = a.firstPage else { fatalError("missing new-book offer") }
            check(first.notebookID == a.placement.itemID && first.pageID == nil)
            check(try await pages.lastCreation() == nil)
            try await rejects(PageCreationError.staleCreation) {
                _ = try await creator.publish(first, notebookID: first.notebookID, pageID: UUID(), excluding: [])
            }
            let wins = try await withThrowingTaskGroup(of: Int.self) { group in
                for _ in 0..<16 {
                    group.addTask {
                        do {
                            _ = try await creator.publish(first, notebookID: first.notebookID,
                                                          pageID: nil, excluding: [])
                            return 1
                        } catch PageCreationError.busy { return 0 }
                        catch PageCreationError.staleCreation { return 0 }
                    }
                }
                return try await group.reduce(0, +)
            }
            guard let ticket = try await pages.lastCreation() else { fatalError("no reservation") }
            check(wins == 1 && ticket.notebookID == first.notebookID)
            check(await pages.snapshot().items.first?.pageIDs == [ticket.pageID])
            try PropertyListEncoder().encode(ticket).write(to: witness("a"))
            print("PASS fresh | empty catalog → \(name) A=\(ticket.notebookID) page=\(ticket.pageID) 1/16")
            return
        }

        let a = try prior("a")
        let edited = try Data(contentsOf: witness("edited"))
        check(try Data(contentsOf: file(a)) == edited)
        check(shown.items.filter { $0.id == a.notebookID && $0.title == name &&
            $0.parentID == nil && $0.pageIDs == [a.pageID] }.count == 1)
        if phase == "place" || phase == "direct" {
            let before = try contents(library)
            try await rejects(LibraryError.duplicateTitle) {
                _ = try await creator.create(.notebook, title: " field NOTES ", in: [], expecting: shown)
            }
            try await rejects(PlacementError.invalidPath) {
                _ = try await creator.create(.notebook, title: "Wrong root", in: ["bad-id"], expecting: shown)
            }
            check(try contents(library) == before)
            let studio = try await creator.create(.folder, title: "Studio", in: [], expecting: shown)
            check(studio.firstPage == nil)
            let path = [studio.placement.itemID.uuidString]
            try await rejects(PlacementError.staleSnapshot) {
                _ = try await creator.create(.notebook, title: name, in: path, expecting: shown)
            }
            let second = try await creator.create(.notebook, title: name, in: path, expecting: studio.placement.snapshot)
            guard let first = second.firstPage else { fatalError("no second offer") }
            check(first.notebookID != a.notebookID && first.notebookID == second.placement.itemID)
            check(first.pageID == nil)
            check(try await pages.lastCreation() == a)
            try first.notebookID.uuidString.write(to: witness("book"), atomically: true, encoding: .utf8)
            if phase == "direct" {
                // A request drafted before B existed cannot invalidate its current button.
                try await rejects(PageCreationError.staleCreation) {
                    _ = try await creator.recover(first.notebookID, expecting: studio.placement.snapshot,
                                                  excluding: [a.notebookID])
                }
                let result = try await creator.publish(first, notebookID: first.notebookID, pageID: nil,
                                                       excluding: [a.notebookID])
                guard let ticket = try await pages.lastCreation() else { fatalError("missing receipt") }
                check(ticket.notebookID == first.notebookID && ticket.pageID != a.pageID)
                check(result.notebookID == ticket.notebookID && result.pageID == ticket.pageID)
                check(try Data(contentsOf: file(a)) == edited)
                try PropertyListEncoder().encode(ticket).write(to: witness("b"))
                try Data(contentsOf: file(ticket)).write(to: witness("blank"))
                print("PASS direct | Studio/\(name) B=\(ticket.notebookID) page=\(ticket.pageID)")
            } else {
                // With no activation known for A, B must not replace its sole recovery receipt.
                let initial = try contents(library)
                try await rejects(PageCreationError.busy) {
                    _ = try await creator.publish(first, notebookID: first.notebookID, pageID: nil, excluding: [])
                }
                check(try contents(library) == initial)
                print("PASS place | Studio/\(name) B=\(first.notebookID) with A receipt preserved")
            }
            return
        }

        guard let folder = shown.items.first(where: { $0.title == "Studio" && $0.kind == .folder }),
              let b = shown.children(of: folder.id).first(where: { $0.title == name && $0.kind == .notebook })
        else { fatalError("lost nested notebook") }
        check(shown.items.count == 3)
        check(try b.id.uuidString == String(contentsOf: witness("book"), encoding: .utf8))
        let visited: Set<UUID> = [a.notebookID]
        let offer = try await creator.recover(b.id, expecting: shown, excluding: visited)
        check(offer.notebookID == b.id && offer.pageID == b.pageIDs.first)
        if phase == "reserve" {
            check(b.pageIDs.isEmpty)
            // End the process exactly at the public reservation boundary.
            let t = try await pages.reserve(in: b.id)
            check(t.pageID != a.pageID && !fm.fileExists(atPath: file(t).path))
            try PropertyListEncoder().encode(t).write(to: witness("b"))
            print("PASS reserve | B page=\(t.pageID) reserved, no archive yet")
            return
        }

        let t = try prior("b")
        check(try await pages.lastCreation() == t)
        let before = try contents(library)
        try await rejects(PageCreationError.staleCreation) {
            _ = try await creator.publish(offer, notebookID: a.notebookID, pageID: offer.pageID, excluding: [])
        }
        try await rejects(PageCreationError.staleCreation) {
            _ = try await creator.publish(offer, notebookID: b.id, pageID: a.pageID, excluding: visited)
        }
        try await rejects(PageCreationError.staleCreation) {
            _ = try await creator.recover(a.notebookID, expecting: shown, excluding: [])
        }
        try await rejects(PageCreationError.staleCreation) {
            _ = try await creator.recover(b.id, expecting: shown, excluding: [b.id])
        }
        let superseded = try await creator.recover(b.id, expecting: shown, excluding: visited)
        try await rejects(PageCreationError.staleCreation) {
            _ = try await creator.publish(superseded, notebookID: b.id, pageID: superseded.pageID, excluding: [b.id])
        }
        try await rejects(PageCreationError.staleCreation) {
            _ = try await creator.publish(superseded, notebookID: b.id, pageID: superseded.pageID, excluding: [])
        }
        let dismissed = try await creator.recover(b.id, expecting: shown, excluding: visited)
        await creator.dismiss(dismissed)
        try await rejects(PageCreationError.staleCreation) {
            _ = try await creator.publish(dismissed, notebookID: b.id, pageID: dismissed.pageID, excluding: visited)
        }
        let retry = try await creator.recover(b.id, expecting: shown, excluding: visited)
        await creator.dismiss(dismissed)
        try await rejects(PageCreationError.staleCreation) {
            _ = try await creator.publish(offer, notebookID: b.id, pageID: offer.pageID, excluding: visited)
        }
        check(try contents(library) == before)
        if phase == "interrupted" {
            let catalog = library.appendingPathComponent("folio-library.plist")
            try fm.moveItem(at: catalog, to: witness("held"))
            try fm.createDirectory(at: catalog, withIntermediateDirectories: false)
            try await rejects(LibraryError.writeFailed) {
                _ = try await creator.publish(retry, notebookID: b.id, pageID: nil, excluding: visited)
            }
            try fm.removeItem(at: catalog)
            try fm.moveItem(at: witness("held"), to: catalog)
            check(await pages.snapshot() == shown && b.pageIDs.isEmpty)
            try Data(contentsOf: file(t)).write(to: witness("blank"))
            print("PASS interrupted | refused catalog write left one unlisted blank and no membership")
        } else {
            check(phase == "publish" || phase == "reopen")
            check(phase == "publish" ? retry.pageID == nil : retry.pageID == t.pageID)
            let result = try await creator.publish(retry, notebookID: b.id, pageID: retry.pageID, excluding: visited)
            check(result.notebookID == b.id && result.pageID == t.pageID)
            check(result.snapshot.items.first(where: { $0.id == b.id })?.pageIDs == [t.pageID])
            try await rejects(PageCreationError.staleCreation) {
                _ = try await creator.publish(retry, notebookID: b.id, pageID: retry.pageID, excluding: visited)
            }
            let bytes = try Data(contentsOf: file(t))
            let page = try PropertyListDecoder().decode(StoredPage.self, from: bytes)
            check(page.id == t.pageID && page.revision == 0 && page.ink.isEmpty)
            check(try bytes == Data(contentsOf: witness("blank")))
            if phase == "reopen" { check(try contents(library) == before) }
            print("PASS \(phase) | same B page, one blank, rejected wrong-owner, stale, visited and duplicate")
        }
        check(try Data(contentsOf: file(a)) == edited)
        check(try await pages.lastCreation() == t)
        let archives = try contents(library).keys.filter { $0.hasSuffix(".folio-page") }
        check(archives.count == 2)
    }
}
