import Foundation

// Separate process for Linux testing only. Apple builds exercise Core Graphics.
#if os(Linux)
struct FixtureCodec: PDFCodec {
    func call(_ mode: String, _ file: URL, _ output: URL, _ data: Data? = nil) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", CommandLine.arguments[1], mode, file.path, output.path]
        let pipe = Pipe()
        p.standardInput = pipe
        try p.run()
        if let data { try pipe.fileHandleForWriting.write(contentsOf: data) }
        try pipe.fileHandleForWriting.close()
        p.waitUntilExit()
        switch p.terminationStatus {
        case 0: return
        case 2: throw TransferError.encrypted
        case 4: throw TransferError.limit
        case 3: throw TransferError.invalidPDF
        default: fatalError("fixture process failed")
        }
    }

    func inspect(_ file: URL) throws -> [PDFSheet] {
        let result = URL(fileURLWithPath: "inspection.json")
        try call("inspect", file, result)
        return try JSONDecoder().decode([PDFSheet].self, from: Data(contentsOf: result))
    }

    func render(_ source: URL, pages: [OutputSheet], to output: URL) throws {
        try call("render", source, output, JSONEncoder().encode(pages))
    }
}
#endif

final class RecordingCodec: PDFCodec {
    let base: any PDFCodec
    var inspections = 0
    var renders = 0

    init(_ base: any PDFCodec) { self.base = base }

    func inspect(_ file: URL) throws -> [PDFSheet] {
        inspections += 1
        return try base.inspect(file)
    }

    func render(_ source: URL, pages: [OutputSheet], to output: URL) throws {
        renders += 1
        try base.render(source, pages: pages, to: output)
    }
}

struct FaultCodec: PDFCodec {
    let base: any PDFCodec
    let interrupt: Bool

    func inspect(_ file: URL) throws -> [PDFSheet] { try base.inspect(file) }

    func render(_ source: URL, pages: [OutputSheet], to output: URL) throws {
        if interrupt {
            try Data("%PDF-1.7".utf8).write(to: output)
            throw TransferError.verification
        }
        // A readable PDF, but the wrong page count and transforms.
        try FileManager.default.copyItem(at: source, to: output)
    }
}

@main
enum Check {
    static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath)
        let directory = root.appendingPathComponent("private")
        let source = root.appendingPathComponent("input.pdf")
        let input = try Data(contentsOf: source)
        let note = root.appendingPathComponent("existing.folio-page")
        try Data([1, 2, 3]).write(to: note)
        #if os(Linux)
        let codec = FixtureCodec()
        #else
        let codec = QuartzCodec()
        #endif
        let recording = RecordingCodec(codec)
        let transfer = PDFTransfer(directory: directory, codec: recording)
        let doc = try transfer.copyIn(source)
        let ids = doc.pages.map(\.id)
        precondition(doc.file != source && ids.count == 5 && Set(ids).count == 5)
        precondition(doc.pages.map(\.sheet.rotation) == [0, 90, 180, 270, 0])
        let manifest = doc.file.deletingLastPathComponent().appendingPathComponent("pages.json")
        let saved = try JSONDecoder().decode([ImportedPDF.Page].self, from: Data(contentsOf: manifest))
        precondition(saved.map(\.id) == ids && saved.map(\.index) == Array(0..<5))
        let ink = Dictionary(uniqueKeysWithValues: ids.enumerated().map { i, id in
            let y = Double(200 + i * 10)
            return (id, [InkLine(x1: 30, y1: y, x2: 100, y2: y)])
        })
        let order = [3, 0, 4, 2, 1].map { ids[$0] }
        let output = try transfer.export(doc, order: order, selected: Array(ids.prefix(4)), ink: ink)
        precondition(output != doc.file && output != source)
        precondition(recording.inspections == 2 && recording.renders == 1)
        print("PASS private import, manifest and selected export")
        func snapshot() throws -> [String: Data] {
            var files = [String: Data]()
            for case let name as String in fm.enumerator(atPath: directory.path)! {
                let url = directory.appendingPathComponent(name)
                let info = try url.resourceValues(forKeys: [.isDirectoryKey])
                files[name] = info.isDirectory == true ? Data() : try Data(contentsOf: url)
            }
            files["note"] = try Data(contentsOf: note)
            files["source"] = try Data(contentsOf: source)
            return files
        }
        for (name, count) in [("hundred", 100), ("at-budget", 4), ("at-bytes", 5)] {
            let url = root.appendingPathComponent(name + ".pdf")
            let bytes = try Data(contentsOf: url)
            if name == "at-bytes" { precondition(bytes.count == PDFTransfer.maxBytes) }
            let boundary = PDFTransfer(directory: root.appendingPathComponent(name), codec: codec)
            let imported = try boundary.copyIn(url)
            let original = try Data(contentsOf: url)
            let copy = try Data(contentsOf: imported.file)
            precondition(imported.pages.count == count && original == bytes && copy == bytes)
            print("PASS exact limit \(name)")
        }
        let baseline = try snapshot()
        precondition(baseline["source"] == input && baseline["note"] == Data([1, 2, 3]))
        func refused(_ label: String, _ expected: TransferError?, _ action: () throws -> URL) throws {
            do {
                _ = try action()
                fatalError("unexpected success: \(label)")
            } catch is CancellationError where expected == nil {
            } catch let error as TransferError where error == expected {}
            let after = try snapshot()
            precondition(after == baseline, label)
            print("PASS \(label)")
        }
        try Data("%PDF-1.7\ninvalid\n%%EOF".utf8).write(to: root.appendingPathComponent("broken.pdf"))
        try input.prefix(input.count / 2).write(to: root.appendingPathComponent("partial.pdf"))
        let atLimit = try Data(contentsOf: root.appendingPathComponent("at-bytes.pdf"))
        try (atLimit + Data([10])).write(to: root.appendingPathComponent("big.pdf"))
        let errors: [(String, TransferError)] = [
            ("broken", .invalidPDF), ("partial", .invalidPDF), ("locked", .encrypted),
            ("over-budget", .limit), ("many", .limit), ("big", .limit), ("oversize", .invalidPDF)
        ]
        for (name, error) in errors {
            let bad = root.appendingPathComponent(name + ".pdf")
            let inspections = recording.inspections
            let before = try Data(contentsOf: bad)
            try refused(name, error) { try transfer.copyIn(bad).file }
            let after = try Data(contentsOf: bad)
            let expectedCalls = ["big", "partial"].contains(name) ? 0 : 1
            precondition(recording.inspections == inspections + expectedCalls)
            precondition(before == after && recording.renders == 1)
        }
        for selection in [[], [UUID()], [ids[0], ids[0]]] {
            try refused("invalid selection", .invalidSelection) {
                try transfer.export(doc, order: order, selected: selection, ink: ink)
            }
        }
        try refused("invalid coordinates", .invalidInk) {
            try transfer.export(doc, order: ids, selected: ids,
                ink: [ids[0]: [InkLine(x1: .nan, y1: 0, x2: 1, y2: 1)]])
        }
        var cancelling = transfer
        let prior = recording.inspections
        cancelling.checkpoint = {
            if recording.inspections > prior { throw CancellationError() }
        }
        try refused("cancel after inspection", nil) { try cancelling.copyIn(source).file }
        precondition(recording.inspections == prior + 1)
        cancelling.checkpoint = {
            if fm.subpaths(atPath: directory.path)?.contains(where: { $0.hasPrefix(".pending-") }) == true {
                throw CancellationError()
            }
        }
        try refused("cancel before renderer", nil) {
            try cancelling.export(doc, order: ids, selected: ids, ink: ink)
        }
        precondition(recording.renders == 1)
        cancelling.checkpoint = {
            let names = fm.subpaths(atPath: directory.path) ?? []
            if names.contains(where: { $0.hasPrefix(".pending-") &&
                ($0.hasSuffix("pages.json") || $0.hasSuffix("export.pdf")) }) {
                throw CancellationError()
            }
        }
        try refused("cancel import before publish", nil) { try cancelling.copyIn(source).file }
        try refused("cancel export after render", nil) {
            try cancelling.export(doc, order: ids, selected: ids, ink: ink)
        }
        let beforeVerification = recording.inspections
        cancelling.checkpoint = {
            if recording.inspections > beforeVerification { throw CancellationError() }
        }
        try refused("cancel verified export before rename", nil) {
            try cancelling.export(doc, order: ids, selected: ids, ink: ink)
        }
        precondition(recording.inspections == beforeVerification + 1)
        try refused("duplicate notebook order", .invalidSelection) {
            try transfer.export(doc, order: Array(ids.dropLast()) + [ids[0]], selected: ids, ink: ink)
        }
        for interrupt in [true, false] {
            let fault = FaultCodec(base: codec, interrupt: interrupt)
            let failing = PDFTransfer(directory: directory, codec: fault)
            try refused(interrupt ? "partial write" : "wrong output", .verification) {
                try failing.export(doc, order: ids, selected: [ids[1]], ink: ink)
            }
        }
        let other = PDFTransfer(directory: root.appendingPathComponent("altered"), codec: codec)
        let altered = try other.copyIn(source)
        let replacement = try Data(contentsOf: root.appendingPathComponent("locked.pdf"))
        try replacement.write(to: altered.file)
        let otherIDs = altered.pages.map(\.id)
        try refused("changed private copy", .changed) {
            try transfer.export(altered, order: otherIDs, selected: otherIDs, ink: [:])
        }
        let unchanged = try Data(contentsOf: altered.file)
        precondition(unchanged == replacement)
    }
}
