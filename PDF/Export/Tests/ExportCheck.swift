import Foundation

/// Test only. The saved bytes are points of a synthetic arrow, never PencilKit data.
@main @MainActor
private struct ExportCheck {
    struct Layer: Encodable {
        let sourceIndex: Int
        let size: CGSize
        let matrix: [CGFloat]
        let ink: [CGPoint]
    }

    static func draw(_ copy: PDFExport.Snapshot, at stage: URL) throws {
        let layers = try copy.sheets.map { sheet in
            Layer(sourceIndex: sheet.sourceIndex, size: sheet.size, matrix: sheet.sourceTransform,
                  ink: sheet.ink.isEmpty ? [] : try JSONDecoder().decode([CGPoint].self, from: sheet.ink))
        }
        let process = Process(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-B", "PDF/Export/Tests/check.py", "compose",
                             String(decoding: try JSONEncoder().encode(layers), as: UTF8.self), stage.path]
        process.standardInput = input
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: copy.source)
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        precondition(process.terminationStatus == 0)
    }

    static func arrow(_ page: PDFNotebook.Page, zoomed: Bool) throws -> Data {
        var view = PaperViewport(pageID: page.id, paper: page.geometry.paperSize, size: page.geometry.paperSize)!
        let path: [CGPoint]
        if zoomed {
            let gesture = view.begin()
            view.sample(gesture, scale: 2, offset: CGPoint(x: 60, y: 240))
            view.end(gesture, cancelled: false)
            path = [[20,120],[160,120],[130,90],[160,120],[130,150]].map { CGPoint(x: $0[0], y: $0[1]) }
        } else {
            path = [[40,180],[110,180],[95,165],[110,180],[95,195]].map { CGPoint(x: $0[0], y: $0[1]) }
        }
        let points = path.map(view.frame.paperPoint)
        view.resize(to: CGSize(width: view.frame.size.height, height: view.frame.size.width))
        precondition(view.pageID == page.id && view.frame.paper == page.geometry.paperSize)
        return try JSONEncoder().encode(points)
    }

    static func supersede(_ book: PDFNotebook, _ old: PDFExport.Request, _ output: URL) async throws {
        let owner = PDFExport()
        var resume: CheckedContinuation<Void, Never>?
        let busy = PDFExport.Request(package: old.package, page: old.page, visit: old.visit, revision: old.revision)
        func mustRefuse(_ request: PDFExport.Request) async throws {
            do {
                _ = try await owner.send(request, from: book, reader: testReader, admitted: { true },
                                         render: { _, _ in fatalError("Repeated export") },
                                         present: { _ in fatalError("Repeated presentation") })
                fatalError("Repeated request accepted")
            } catch PDFImportError.unavailable {}
        }
        let first = Task { @MainActor in
            try await owner.send(old, from: book, reader: testReader, admitted: { true }, render: { copy, url in
                try draw(copy, at: url)
                await withCheckedContinuation { resume = $0 }
            }, present: { _ in fatalError("Cancelled job reached Files") })
        }
        while resume == nil { await Task.yield() }
        try await mustRefuse(busy)
        owner.cancel(old)
        let fresh = PDFExport.Request(package: old.package, page: old.page, visit: old.visit, revision: old.revision)
        let sent = try await owner.send(fresh, from: book, reader: testReader, admitted: { true }, render: { copy, url in
            owner.cancel(old)
            resume!.resume()
            do {
                _ = try await first.value
                fatalError("Stale completion accepted")
            } catch is CancellationError {}
            try draw(copy, at: url)
        }, present: { file in
            try FileManager.default.copyItem(at: file, to: output)
            return true
        })
        precondition(sent)
        try await mustRefuse(fresh)
        try await mustRefuse(busy)
        print("PASS superseded completion and duplicate request refused, fresh copy delivered exactly once")
    }

    static func subsets(_ book: PDFNotebook, _ output: URL) async throws {
        let exporter = PDFExport()
        let ids = book.pages.map(\.id)
        precondition(ids.count == 3 && book.writer.active == ids[1])
        let owner = NotebookRoutes.Page(book: book.package, pageID: ids[1], session: book.writer.paperSession,
                                        order: ids, revision: 1)
        let ticket = UUID().uuidString
        let legacy: [String: Any] = [
            "op": "exportPDF", "ticket": ticket, "book": book.package.uuidString,
            "page": ids[1].uuidString, "source": ids[1].uuidString, "folder": "",
            "visit": owner.session.uuidString, "revision": "1"
        ]
        func decode(_ packet: [String: Any]) -> PDFExport.Request? {
            PDFExport.Request(packet: packet, ticket: ticket, owner: owner)
        }
        precondition(decode(legacy)!.pageIDs == nil)
        let a = ids[0].uuidString, b = ids[1].uuidString, c = ids[2].uuidString
        let good = legacy.merging(["pageIDs": "\(a),\(c)"]) { _, new in new }
        for key in legacy.keys {
            var bad = good
            bad.removeValue(forKey: key)
            precondition(decode(bad) == nil)
            bad[key] = key == "revision" ? "0" : UUID().uuidString
            precondition(decode(bad) == nil)
        }
        let invalidSelections: [Any] = ["", " ", ",", ",\(a)", "\(a),", "\(a),,\(c)", "\(a), \(b)",
                                        "\(a),\(a.lowercased())", "\(c),\(a)", UUID().uuidString,
                                        "\(b),\(UUID().uuidString)", "not-a-page", NSNull(), [a], 0, false]
        for value in invalidSelections {
            var bad = good
            bad["pageIDs"] = value
            precondition(decode(bad) == nil)
        }
        precondition(decode(good.merging(["extra": ""]) { _, new in new }) == nil)
        let reordered = NotebookRoutes.Page(book: owner.book, pageID: owner.pageID, session: owner.session,
                                            order: [ids[1], ids[0], ids[2]], revision: 1)
        let stale = PDFExport.Request(packet: good, ticket: ticket, owner: reordered)!
        do {
            _ = try await exporter.send(stale, from: book, reader: testReader, admitted: { true },
                render: { _, _ in fatalError("Reordered owner rendered") },
                present: { _ in fatalError("Reordered owner presented") })
            fatalError("Reordered owner accepted")
        } catch PDFImportError.mismatch {}
        print("PASS legacy omission, strict packet scope and selection, stale notebook order refused")

        func request(_ selection: [UUID]) -> PDFExport.Request {
            PDFExport.Request(package: book.package, page: ids[1], visit: book.writer.paperSession,
                              revision: 1, pageIDs: selection)
        }
        for invalid in [[], [ids[0], ids[0]], [UUID()], [ids[2], ids[0]], [ids[0], UUID()]] {
            do {
                _ = try await exporter.send(request(invalid), from: book, reader: testReader, admitted: { true },
                    render: { _, _ in fatalError("Invalid selection rendered") },
                    present: { _ in fatalError("Invalid selection presented") })
                fatalError("Accepted invalid selection")
            } catch PDFImportError.mismatch {}
        }
        for indices in [[1], [0, 2], [1, 2]] {
            let selection = indices.map { ids[$0] }
            var packet = legacy
            packet["pageIDs"] = selection.map(\.uuidString).joined(separator: ",")
            let job = decode(packet)!
            packet["pageIDs"] = ""
            precondition(job.pageIDs == selection)
            let sent = try await exporter.send(job, from: book, reader: testReader,
                admitted: { true }, render: { copy, file in
                    precondition(copy.sourcePageCount == 3 && copy.sheets.map(\.id) == selection)
                    precondition(copy.sheets.map(\.sourceIndex) == indices)
                    precondition(copy.sheets.map(\.revision) == indices.map { $0 == 1 ? 1 : 0 })
                    try draw(copy, at: file)
                }, present: { file in
                    let name = indices.map(String.init).joined() + ".pdf"
                    try FileManager.default.copyItem(at: file, to: output.appendingPathComponent(name))
                    return true
                })
            precondition(sent && book.writer.active == ids[1])
        }
        print("PASS rejected empty, duplicate, foreign, reversed and mixed selections")
    }

    static func main() async throws {
        let mode = CommandLine.arguments[1]
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let output = URL(fileURLWithPath: CommandLine.arguments[3])
        let library = try await PDFLibrary(root: root, blank: Data(), reader: testReader,
                                           decode: { _ in }, prepare: { $0 })
        if mode == "seed" || mode == "zoom" {
            try await library.addPDF(from: root.appendingPathComponent("Lecture.pdf"), admitted: { true })
            let book = library.background!, second = book.pages[1]
            let marks = try arrow(second, zoomed: mode == "zoom")
            let writer = book.writer
            _ = try await writer.pages.open(second.id)
            try writer.select(second.id)
            let change = writer.pages.replace(marks, on: second.id)!
            let saved = try await writer.pages.persist(change)
            precondition(saved)
            return
        }

        let book = library.background!, writer = book.writer
        let first = book.pages[0].id, last = book.pages[1].id
        let original = writer.pages.snapshot(for: last)!
        precondition(writer.active == last && original.revision == 1 && !original.pending)
        if mode == "subsets" {
            try await subsets(book, output)
            return
        }
        let expected = try arrow(book.pages[1], zoomed: false)
        precondition(original.archive == expected)
        let exporter = PDFExport()
        let request = PDFExport.Request(package: mode == "wrongBook" ? UUID() : book.package,
                                        page: mode == "wrongPage" ? first : last,
                                        visit: mode == "wrongVisit" ? UUID() : writer.paperSession,
                                        revision: mode == "wrongRevision" ? UInt64(0) : original.revision)
        if mode == "supersede" {
            try await supersede(book, request, output)
            return
        }
        let fm = FileManager.default
        let source = writer.paperDirectory.appendingPathComponent("source.pdf")
        let hidden = root.appendingPathComponent("unavailable.pdf")
        let live = writer.paperDirectory.appendingPathComponent("folio-pages")
        let paused = writer.paperDirectory.appendingPathComponent("paused")
        let record = live.appendingPathComponent(last.uuidString + ".folio-page")
        if mode == "missing" { try fm.moveItem(at: source, to: hidden) }
        if mode == "archive" { try fm.moveItem(at: record, to: hidden) }
        if mode == "pending" || mode == "refused" {
            _ = try await writer.pages.open(first)
            let edit = writer.pages.replace(expected, on: first)!
            if mode == "refused" {
                try fm.moveItem(at: live, to: paused)
                do {
                    _ = try await writer.pages.persist(edit)
                    fatalError("Save should fail")
                } catch { try fm.moveItem(at: paused, to: live) }
                precondition(writer.pages.pendingPageIDs == [first])
            }
        }
        if mode == "preCancel" { exporter.cancel(request) }
        var admissions = 0
        var rendered = false, presented = false, staged: URL?
        let mayRender = ["export", "cancel", "cancelRender", "laterEdit", "cancelTask", "short", "partial", "occupied"]
        do {
            let sent = try await exporter.send(request, from: book, reader: testReader, admitted: {
                admissions += 1
                return library.current.writer === writer && mode != "busy" && (mode != "detached" || admissions == 1)
            }, render: { copy, file in
                precondition(!rendered && mayRender.contains(mode), "Unexpected render in \(mode)")
                rendered = true
                staged = file
                precondition(copy.sheets.map(\.id) == [first,last] && copy.sheets.map(\.revision) == [0,1])
                if mode == "partial" {
                    try Data([1]).write(to: file)
                    throw PDFImportError.unavailable
                }
                if mode == "short" {
                    try Data(contentsOf: root.appendingPathComponent("one.pdf")).write(to: file)
                    return
                }
                if mode == "cancelRender" { exporter.cancel(request) }
                if mode == "laterEdit" {
                    let edit = writer.pages.replace(Data(), on: last)!
                    let saved = try await writer.pages.persist(edit)
                    precondition(saved)
                    try writer.select(first)
                }
                try draw(copy, at: file)
                if mode == "cancelTask" { withUnsafeCurrentTask { $0?.cancel() } }
            }, present: { file in
                precondition(!presented && file == staged && ["export", "laterEdit", "cancel", "occupied"].contains(mode))
                presented = true
                if mode == "cancel" { return false }
                try fm.copyItem(at: file, to: output)
                return true
            })
            precondition((sent && ["export", "laterEdit"].contains(mode)) || (!sent && mode == "cancel"))
        } catch {
            precondition(!["export", "laterEdit", "cancel"].contains(mode), "unexpected error \(error)")
        }
        precondition(rendered == mayRender.contains(mode))
        precondition(presented == ["export", "laterEdit", "cancel", "occupied"].contains(mode))
        if let staged { precondition(!fm.fileExists(atPath: staged.deletingLastPathComponent().path)) }
        if mode == "missing" { try fm.moveItem(at: hidden, to: source) }
        if mode == "archive" { try fm.moveItem(at: hidden, to: record) }
        if mode == "laterEdit" {
            precondition(writer.active == first && writer.pages.snapshot(for: last)?.revision == 2)
        } else {
            precondition(writer.active == last && writer.pages.snapshot(for: last)?.archive == expected)
        }
        precondition(mode == "occupied" || fm.fileExists(atPath: output.path) == ["export", "laterEdit"].contains(mode))
        print("PASS \(mode)")
    }
}
