import Foundation

#if os(Linux)
/// Supply only raw page boxes, rotation and a checksum. All mapping and storage logic is Swift.
private struct Boxes: Decodable {
    let media, crop: CGRect
    let rotation: Int
    let userUnit: CGFloat
}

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

let testReader = PDFReader(inspect: { bytes in
    let boxes = try JSONDecoder().decode([Boxes].self, from: fixture("boxes", bytes))
    return try boxes.map {
        try PDFGeometry(media: $0.media, crop: $0.crop, rotation: $0.rotation, userUnit: $0.userUnit)
    }
}, sha256: { try fixture("digest", $0) })
#else
let testReader = PDFReader.quartz
#endif
