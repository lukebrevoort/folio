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
