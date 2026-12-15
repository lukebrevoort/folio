import Foundation

@main
struct PaperCheck {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let a: UUID
        let b: UUID
        let archive = Data([0, 255, 7, 42])
        func record(_ page: UUID) -> URL { root.appendingPathComponent(page.uuidString + ".folio-paper") }
        func ink(_ page: UUID) throws -> Data {
            try Data(contentsOf: root.appendingPathComponent("folio-pages/\(page.uuidString).folio-page"))
        }
        do {
            let book = try InkNotebook(directory: root)
            try await book.resume(blank: Data())
            a = book.active!
            let edit = book.pages.replace(archive, on: a)!
            let paper = PagePaper(notebook: book)
            do {
                try paper.select("grid", page: a, session: book.paperSession)
                fatalError("accepted pending ink")
            } catch InkNotebookError.unsavedInk {}
            let saved = try await book.pages.persist(edit)
            precondition(saved)
            let before = try ink(a)
            let index = root.appendingPathComponent("folio-notebook.plist")
            let legacy = try Data(contentsOf: index)
            precondition(paper.current() == "blank")
            try paper.select("blank", page: a, session: book.paperSession)
            precondition(!FileManager.default.fileExists(atPath: record(a).path))
            for id in ["grid", "dot-grid", "blank", "ruled"] {
                try paper.select(id, page: a, session: book.paperSession)
                precondition(PagePaper(notebook: book).current() == id)
            }
            let unchanged = try Data(contentsOf: index)
            let after = try ink(a)
            precondition(legacy == unchanged && before == after && book.pages.snapshot(for: a)!.canUndo)
            let old = book.paperSession
            try await book.create(blank: Data([17]))
            b = book.active!
            precondition(b != a && paper.current() == "blank")
            do {
                try paper.select("grid", page: a, session: book.paperSession)
                fatalError("accepted stale page")
            } catch PagePaper.Failure.stalePage {}
            try book.select(a)
            do {
                try paper.select("grid", page: a, session: old)
                fatalError("stale A changed A after A → B → A")
            } catch PagePaper.Failure.stalePage {}
            precondition(paper.current() == "ruled")
            try book.select(b)
            for bad in [nil, "", "graph"] as [String?] {
                do {
                    try paper.select(bad, page: b, session: book.paperSession)
                    fatalError("accepted unsupported choice")
                } catch PagePaper.Failure.invalidChoice {}
            }
            let second = try ink(b)
            let token = book.paperSession
            let attempts = (0..<12).map { _ in
                Task { @MainActor in
                    do {
                        try paper.select("grid", page: b, session: token)
                        return 1
                    } catch PagePaper.Failure.stalePage { return 0 }
                }
            }
            var accepted = 0
            for task in attempts { accepted += try await task.value }
            precondition(accepted == 1)
            print("PASS stale A → B → A and concurrent duplicates (1 accepted, 11 refused)")
            let failing = PagePaper(notebook: book, writeError: CocoaError(.fileWriteNoPermission))
            do {
                try failing.select("blank", page: b, session: book.paperSession)
                fatalError("acknowledged failed write")
            } catch let error as CocoaError where error.code == .fileWriteNoPermission {}
            let same = try ink(b)
            precondition(second == same && failing.current() == "grid")
            print("PASS legacy read and blank no-op, four choices, unchanged index and ink, undo, pending/stale/invalid refusals, failed write")
        }
        // Give B an exact copy of A, including page UUIDs. Only the owner
        // and the selection session distinguish the requests.
        let clone = root.appendingPathExtension("clone")
        defer { try? FileManager.default.removeItem(at: clone) }
        try FileManager.default.copyItem(at: root, to: clone)
        let other = try InkNotebook(directory: clone)
        try await other.resume(blank: Data())
        _ = try await other.pages.open(b)
        let otherPaper = PagePaper(notebook: other)
        let book = try InkNotebook(directory: root)
        try await book.resume(blank: Data())
        let paper = PagePaper(notebook: book)
        let second = try await book.pages.open(b)
        precondition(book.active == b && paper.current() == "grid" && second.archive == Data([17]))
        let otherFile = clone.appendingPathComponent(b.uuidString + ".folio-paper")
        let originalOther = try Data(contentsOf: otherFile)
        do {
            try otherPaper.select("blank", page: b, session: book.paperSession)
            fatalError("foreign session accepted")
        } catch PagePaper.Failure.stalePage {}
        try paper.select("dot-grid", page: b, session: book.paperSession)
        let preservedOther = try Data(contentsOf: otherFile)
        precondition(originalOther == preservedOther && otherPaper.current() == "grid")
        try paper.select("grid", page: b, session: book.paperSession)
        print("PASS cloned notebooks with identical IDs isolated")
        let first = try await book.pages.open(a)
        try book.select(a)
        precondition(paper.current() == "ruled" && first.archive == archive && first.revision == 1)
        print("PASS two-page reopen and isolation")
        let original = try ink(a)
        let foreign = try Data(contentsOf: record(b))
        for data in [Data(), Data([255]), Data(repeating: 1, count: 1024), foreign,
                     Data("folio-paper/2\n\(a.uuidString)\nblank\n".utf8),
                     Data("folio-paper/1\n\(a.uuidString)\nunknown\n".utf8)] {
            try data.write(to: record(a))
            precondition(PagePaper(notebook: book).current() == "")
            do {
                try paper.select("grid", page: a, session: book.paperSession)
                fatalError("overwrote invalid metadata")
            } catch PagePaper.Failure.invalidRecord {}
            let preserved = try Data(contentsOf: record(a))
            precondition(data == preserved && paper.current() == "")
            try book.select(b)
            precondition(paper.current() == "grid")
            try book.select(a)
        }
        let after = try ink(a)
        precondition(original == after)
        print("PASS six malformed, unsupported or foreign records preserved")
    }
}
