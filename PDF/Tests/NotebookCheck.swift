import Foundation
import NotebookPages
#if canImport(CryptoKit)
import CryptoKit
#endif

// The Linux helper lives exclusively in the synthetic harness.
private func fingerprint(_ bytes: Data) throws -> Data {
    #if os(Linux)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sha256sum")
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    try input.fileHandleForWriting.write(contentsOf: bytes)
    try input.fileHandleForWriting.close()
    process.waitUntilExit()
    let hex = output.fileHandleForReading.readDataToEndOfFile().prefix(64)
    guard process.terminationStatus == 0, hex.count == 64 else { throw TransferError.verification }
    return try Data(stride(from: 0, to: 64, by: 2).map { i in
        guard let byte = UInt8(String(decoding: hex[i..<(i+2)], as: UTF8.self), radix: 16)
        else { throw TransferError.verification }
        return byte
    })
    #else
    return Data(SHA256.hash(data: bytes))
    #endif
}

@main
enum NotebookCheck {
    static func main() async throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        #if os(Linux)
        let codec = FixtureCodec()
        #else
        let codec = QuartzCodec()
        #endif
        let worker = PDFNotebook(directory: root.appendingPathComponent("packages"),
                                 codec: codec, sha256: fingerprint)
        let input = root.appendingPathComponent("two.pdf")
        let receipt = root.appendingPathComponent("book-id")
        let mode = CommandLine.arguments[2]
        if mode == "seed" {
            let other = try NotebookPages(appData: root.appendingPathComponent("unrelated"))
            let id = try await other.apply(.create(.notebook, title: "Unrelated", parentID: nil)).itemID
            let ticket = try await other.reserve(in: id)
            _ = try await other.finish(ticket, initialArchive: Data("other ink".utf8))
            return
        }
        if mode == "import" {
            let line = InkLine(x1: 40, y1: 180, x2: 110, y2: 180)
            let book = try await worker.importCopy(input, markup: [1: [line]])
            try Data(book.uuidString.utf8).write(to: receipt, options: .withoutOverwriting)
            return
        }
        if mode == "abort" {
            do {
                let outside = InkLine(x1: 0, y1: 0, x2: 1000, y2: 10)
                _ = try await worker.importCopy(input, markup: [1: [outside]])
                fatalError("published a partial notebook")
            } catch TransferError.invalidInk { return }
        }
        let book = UUID(uuidString: try String(contentsOf: receipt, encoding: .utf8))!
        if mode == "reject" {
            do {
                _ = try await worker.exportCopy(book)
                fatalError("exported damaged notebook")
            } catch TransferError.changed { return }
        }
        let opened = try await worker.reopen(book)
        let pages = opened.document.pages
        precondition(pages.count == 2 && opened.order == pages.map(\.id))
        precondition(pages.map(\.sheet.displayed) == [
            PDFSheet(width: 280, height: 380, rotation: 0),
            PDFSheet(width: 420, height: 310, rotation: 0)
        ])
        precondition(opened.ink[pages[0].id]?.isEmpty == true && opened.ink[pages[1].id]?.count == 1)
        _ = try await worker.exportCopy(book)
    }
}
