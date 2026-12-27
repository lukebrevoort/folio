import Foundation

#if os(Linux)
/// Supply only raw page boxes, rotation and a checksum. All mapping and storage logic is Swift.
private struct Boxes: Decodable {
    let media, crop: CGRect
    let rotation: Int
    let userUnit: CGFloat
}

#if NAVIGATION_TEST
// One Linux integration host owns one interpreter. The helper forks a fresh
// child per operation. Serialize the entire frame exchange, including errors.
private final class FixtureWorker: @unchecked Sendable {
    private let lock = NSLock()
    private var worker: Process?
    private var input: FileHandle?
    private var output: FileHandle?

    private func stop() {
        try? input?.close()
        try? output?.close()
        worker?.waitUntilExit()
        worker = nil
        input = nil
        output = nil
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        stop()
    }

    func run(_ operation: String, _ data: Data) throws -> Data {
        lock.lock()
        defer { lock.unlock() }
        if worker == nil {
            let process = Process(), request = Pipe(), reply = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["python3", "-B", "PDF/Tests/fixture.py", "worker"]
            process.standardInput = request
            process.standardOutput = reply
            try process.run()
            worker = process
            input = request.fileHandleForWriting
            output = reply.fileHandleForReading
        }
        guard let input, let output, worker?.isRunning == true else {
            stop()
            throw PDFImportError.unsupported
        }
        let status: UInt8, result: Data
        do {
            try input.write(contentsOf: Data("\(operation) \(data.count)\n".utf8))
            try input.write(contentsOf: data)
            let header = output.readData(ofLength: 5)
            guard header.count == 5 else { throw PDFImportError.unsupported }
            status = header[0]
            let count = header.dropFirst().reduce(0) { $0 * 256 + Int($1) }
            guard count <= 1024 * 1024 else { throw PDFImportError.unsupported }
            result = output.readData(ofLength: count)
            guard result.count == count else { throw PDFImportError.unsupported }
        } catch {
            stop()
            throw error
        }
        if status == 2 { throw PDFImportError.limit }
        guard status == 0 else { throw PDFImportError.unsupported }
        return result
    }
}

private let fixtureWorker: FixtureWorker = {
    atexit { fixtureWorker.close() }
    return FixtureWorker()
}()

private func fixture(_ operation: String, _ data: Data) throws -> Data {
    try fixtureWorker.run(operation, data)
}
#else
private func fixture(_ operation: String, _ data: Data) throws -> Data {
    let process = Process(), input = Pipe(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", "-B", "PDF/Tests/fixture.py", operation]
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    try input.fileHandleForWriting.write(contentsOf: data)
    try input.fileHandleForWriting.close()
    let result = try output.fileHandleForReading.readToEnd() ?? Data()
    process.waitUntilExit()
    if process.terminationStatus == 2 { throw PDFImportError.limit }
    guard process.terminationStatus == 0 else { throw PDFImportError.unsupported }
    return result
}

#endif

let testReader = PDFReader(inspect: { bytes in
    let boxes = try JSONDecoder().decode([Boxes].self, from: fixture("boxes", bytes))
    return try boxes.map {
        try PDFGeometry(media: $0.media, crop: $0.crop, rotation: $0.rotation, userUnit: $0.userUnit)
    }
}, sha256: { try fixture("digest", $0) })
#else
let testReader = PDFReader.quartz
#endif
