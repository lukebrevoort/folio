import Foundation

private func check(_ ok: Bool, _ label: String) {
    precondition(ok, label)
    print("PASS", label)
}

private func refused(_ label: String, _ action: () throws -> Void) {
    do { try action(); fatalError(label) } catch { print("PASS refused", label) }
}

@main @MainActor
struct Check {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[2])
        let fm = FileManager.default
        let a = Data([13, 24]), b = Data([55, 33])
        let book = try InkNotebook(directory: root)
        try await book.resume(blank: a)
        let first = book.firstPageID!
        _ = try await book.pages.open(book.active!)
        let initial = try await book.pages.open(first)
        let nav = try WriterNavigation(writer: book, settled: { true }, decode: { _ in })
        let paper = NotebookPaper(nav)
        let index = root.appendingPathComponent("folio-notebook.plist")
        func archive(_ id: UUID) throws -> Data {
            try Data(contentsOf: root.appendingPathComponent("folio-pages/\(id).folio-page"))
        }
        func file(_ id: UUID) -> URL { root.appendingPathComponent("folio-paper-\(id).v1") }
        let legacy = root.appendingPathComponent("paper.plist")
        check(initial.archive == a, "first ink")
        if CommandLine.arguments[1] == "reopen" {
            let second = book.active!
            let restored = try await book.pages.open(second)
            check(second != first && restored.archive == b, "second ink")
            check(try paper.displayed().style == .dot, "second dot")
            try book.select(first)
            check(try paper.displayed().style == .grid, "first grid")
            check(try Data(contentsOf: legacy) == a, "old file preserved")
            return
        }
        try a.write(to: legacy)
        let pdf = try WriterNavigation(writer: book, catalog: FixedCatalog(book, nav.book), settled: { true }, decode: { _ in })
        refused("fixed PDF") { _ = try NotebookPaper(pdf).begin() }
        let old = try Data(contentsOf: index)
        let bytes = try archive(first)
        check(try paper.displayed().style == .blank, "absent defaults blank")
        try paper.apply(.blank, to: paper.begin())
        check(!fm.fileExists(atPath: file(first).path), "no implicit creation")
        let cancelled = try paper.begin()
        let live = try paper.begin()
        paper.cancel(cancelled)
        refused("replaced picker") { try paper.apply(.dot, to: cancelled) }
        try paper.apply(.ruled, to: live)
        refused("duplicate") { try paper.apply(.blank, to: live) }
        let dismiss = try paper.begin()
        paper.cancel(dismiss)
        refused("cancelled") { try paper.apply(.grid, to: dismiss) }
        let before = try Data(contentsOf: file(first))
        let attempt = try paper.begin()
        if geteuid() != 0 {
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
            defer { try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
            refused("directory denies atomic write") { try paper.apply(.grid, to: attempt) }
        } else { print("SKIP permission denial as root") }
        check(try Data(contentsOf: file(first)) == before, "prior ruled bytes")
        try paper.apply(.grid, to: paper.begin())
        check(try Data(contentsOf: index) == old, "index unchanged")
        check(try archive(first) == bytes, "first file unchanged")
        let clone = root.appendingPathComponent("another-notebook")
        try fm.createDirectory(at: clone, withIntermediateDirectories: false)
        try old.write(to: clone.appendingPathComponent("folio-notebook.plist"))
        try fm.copyItem(at: root.appendingPathComponent("folio-pages"), to: clone.appendingPathComponent("folio-pages"))
        let twin = try InkNotebook(directory: clone)
        _ = try await twin.pages.open(first)
        let otherNav = try WriterNavigation(writer: twin, settled: { true }, decode: { _ in })
        let otherPaper = NotebookPaper(otherNav)
        let foreign = try otherPaper.begin()
        check(foreign.style == .blank, "same UUID separate directory")
        refused("other writer") { try paper.apply(.dot, to: foreign) }
        let stale = try paper.begin()
        try await book.create(blank: b)
        let second = book.active!
        check(try paper.displayed().style == .blank, "independent second")
        try book.select(first)
        refused("first-second-first") { try paper.apply(.dot, to: stale) }
        try book.select(second)
        let secondBytes = try archive(second)
        let other = try Data(contentsOf: file(first))
        for invalid in [other, Data("unknown".utf8), Data(repeating: 1, count: 129)] {
            let selection = try paper.begin()
            try invalid.write(to: file(second))
            refused("foreign or malformed sidecar") { try paper.apply(.dot, to: selection) }
            check(try Data(contentsOf: file(second)) == invalid, "preserved")
            try fm.removeItem(at: file(second))
        }
        try paper.apply(.dot, to: paper.begin())
        check(try archive(second) == secondBytes, "second file unchanged")
        let dirty = try paper.begin()
        _ = book.pages.replace(a, on: second)
        refused("pending ink") { try paper.apply(.blank, to: dirty) }
        check(try archive(second) == secondBytes, "pending stays in memory")
        let size = CGSize(width: 112, height: 140)
        var viewport = PaperViewport(pageID: first, paper: size, size: size)!
        let held = stale.page
        check(stale.pattern(book: held.book, visit: held.session, viewport: viewport)?.marks.count == 7, "stored grid geometry")
        check(stale.pattern(book: held.book, visit: book.paperSession, viewport: viewport) == nil, "recycled visit")
        check(stale.pattern(book: second, visit: held.session, viewport: viewport) == nil, "wrong book")
        let wrong = PaperViewport(pageID: second, paper: size, size: size)!
        check(stale.pattern(book: held.book, visit: held.session, viewport: wrong) == nil, "wrong page")
        for (style, count) in [(PaperStyle.blank, 0), (.ruled, 4), (.grid, 7), (.dot, 12)] {
            let pattern = PaperPattern(style: style, frame: viewport.frame)!
            check(pattern.marks.count == count, "\(style) \(count) marks")
        }
        viewport.resize(to: CGSize(width: 224, height: 320))
        let resized = PaperPattern(style: .dot, frame: viewport.frame)!
        check(resized.clip == CGRect(x: 0, y: 20, width: 224, height: 280), "finite clip")
        check(resized.marks.first == .dot(CGPoint(x: 56, y: 76)), "resize anchor")
        let token = viewport.begin()
        viewport.sample(token, scale: 3, offset: CGPoint(x: 12, y: 15))
        let zoom = PaperPattern(style: .grid, frame: viewport.frame)!
        check(zoom.marks.first == .line(CGPoint(x: -12, y: 69), CGPoint(x: 324, y: 69)), "pan zoom line")
        check(PaperPattern(style: .dot, frame: .init(scale: .nan, offset: .zero, size: size, paper: size)) == nil,
              "invalid geometry")
    }
}

@MainActor
private final class FixedCatalog: NotebookCatalog {
    let current: OriginalPageTurns
    let fixedPages = true
    let needsLibrary = false
    init(_ writer: InkNotebook, _ id: UUID) { current = OriginalPageTurns(originalID: id, writer: writer) }
    func shelf(visit: UUID) -> SavedShelf { fatalError() }
    func open(book: UUID, page: UUID, admitted: @MainActor () -> Bool) async throws { fatalError() }
    func addPDF(from file: URL, admitted: @MainActor () -> Bool) async throws { fatalError() }
    func turn(_ request: NotebookRoutes.Request, admitted: @MainActor () -> Bool)
        async throws -> NotebookRoutes.Acknowledgment { fatalError() }
}
