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
            let paper = PagePaper(directory: root)
            do {
                try paper.select("grid", page: a, in: book)
                fatalError("accepted pending ink")
            } catch InkNotebookError.unsavedInk {}
            let saved = try await book.pages.persist(edit)
            precondition(saved)
            let before = try ink(a)
            let index = root.appendingPathComponent("folio-notebook.plist")
            let legacy = try Data(contentsOf: index)
            precondition(paper.current(a) == "blank")
            try paper.select("blank", page: a, in: book)
            precondition(!FileManager.default.fileExists(atPath: record(a).path))
            for id in ["grid", "dot-grid", "blank", "ruled"] {
                try paper.select(id, page: a, in: book)
                precondition(PagePaper(directory: root).current(a) == id)
            }
            let unchanged = try Data(contentsOf: index)
            let after = try ink(a)
            precondition(legacy == unchanged && before == after && book.pages.snapshot(for: a)!.canUndo)
            try await book.create(blank: Data([17]))
            b = book.active!
            precondition(b != a && paper.current(b) == "blank")
            do {
                try paper.select("grid", page: a, in: book)
                fatalError("accepted stale page")
            } catch PagePaper.Failure.stalePage {}
            for bad in [nil, "", "graph"] as [String?] {
                do {
                    try paper.select(bad, page: b, in: book)
                    fatalError("accepted unsupported choice")
                } catch PagePaper.Failure.invalidChoice {}
            }
            let second = try ink(b)
            try paper.select("grid", page: b, in: book)
            let failing = PagePaper(directory: root) { _, _ in throw CocoaError(.fileWriteNoPermission) }
            do {
                try failing.select("blank", page: b, in: book)
                fatalError("acknowledged failed write")
            } catch let error as CocoaError where error.code == .fileWriteNoPermission {}
            let same = try ink(b)
            precondition(second == same && failing.current(b) == "grid")
            print("PASS legacy read and blank no-op, four choices, unchanged index and ink, undo, pending/stale/invalid refusals, failed write")
        }
        let book = try InkNotebook(directory: root)
        try await book.resume(blank: Data())
        let paper = PagePaper(directory: root)
        let second = try await book.pages.open(b)
        precondition(book.active == b && paper.current(b) == "grid" && second.archive == Data([17]))
        let first = try await book.pages.open(a)
        try book.select(a)
        precondition(paper.current(a) == "ruled" && first.archive == archive && first.revision == 1)
        print("PASS two-page reopen and isolation")
        let original = try ink(a)
        let foreign = try Data(contentsOf: record(b))
        for data in [Data(), Data([255]), Data(repeating: 1, count: 1024), foreign,
                     Data("folio-paper/2\n\(a.uuidString)\nblank\n".utf8),
                     Data("folio-paper/1\n\(a.uuidString)\nunknown\n".utf8)] {
            try data.write(to: record(a))
            precondition(PagePaper(directory: root).current(a) == "")
            do {
                try paper.select("grid", page: a, in: book)
                fatalError("overwrote invalid metadata")
            } catch PagePaper.Failure.invalidRecord {}
            let preserved = try Data(contentsOf: record(a))
            precondition(data == preserved && paper.current(b) == "grid")
        }
        let after = try ink(a)
        precondition(original == after)
        print("PASS six malformed, unsupported or foreign records preserved")
    }
}
