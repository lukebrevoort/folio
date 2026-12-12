import Foundation

@main
struct EvidenceFixtures {
    static func main() throws {
        let id = UUID()
        let blank = FolioEvidence(active: id, revision: 0, ink: Data([0]))
        let saved = FolioEvidence(active: id, revision: 2, ink: Data([1]))
        try saved.requireCommit(after: blank, strokeCount: 1)
        try saved.requireReopen(of: saved, strokeCount: 1)

        func rejects(_ verify: () throws -> Void) {
            do { try verify(); fatalError("Expected negative fixture to fail") }
            catch {}
        }

        rejects { try saved.requireCommit(after: blank, strokeCount: 0) }
        rejects { try saved.requireCommit(after: blank, strokeCount: 2) }
        rejects { try blank.requireCommit(after: blank, strokeCount: 1) }
        for mismatch in [
            FolioEvidence(active: UUID(), revision: 2, ink: saved.ink),
            FolioEvidence(active: id, revision: 3, ink: saved.ink),
            FolioEvidence(active: id, revision: 2, ink: Data([2])),
        ] {
            rejects { try mismatch.requireReopen(of: saved, strokeCount: 1) }
        }

        let store = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let pages = store.appendingPathComponent("folio-pages")
        try FileManager.default.createDirectory(at: pages, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: store) }
        let index = store.appendingPathComponent("folio-notebook.plist")
        let page = pages.appendingPathComponent(id.uuidString + ".folio-page")
        func write(_ value: [String: Any], to destination: URL) throws {
            try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
                .write(to: destination)
        }
        try write(["order": [id.uuidString], "active": id.uuidString], to: index)
        try write(["format": 1, "id": id.uuidString, "revision": 2, "ink": saved.ink], to: page)
        let decoded = try FolioEvidence.read(store)
        precondition(decoded == saved)
        try write(["format": 2, "id": id.uuidString, "revision": 2, "ink": saved.ink], to: page)
        rejects { _ = try FolioEvidence.read(store) }

        let width = FolioEvidence.Stroke.width
        let height = FolioEvidence.Stroke.height
        let paper = [UInt8](repeating: 250, count: width * height)
        func withMark(columns: [Int], rows: [Int]) -> [UInt8] {
            var image = paper
            for row in rows {
                for column in columns { image[row * width + column] = 40 }
            }
            return image
        }
        let columns = Array(28...227)
        let drawn = withMark(columns: columns, rows: [31, 32, 33])
        let restored = withMark(columns: columns, rows: [31, 32, 33, 34])
        // Some antialiasing is acceptable; the stroke's dark core is still present.
        var antialiased = restored
        for column in columns { antialiased[34 * width + column] = 231 }
        let (marked, matching) = try FolioEvidence.rendering(blank: paper, drawn: drawn, reopened: drawn)
        precondition(marked == 600 && matching == 600)
        _ = try FolioEvidence.rendering(blank: paper, drawn: drawn, reopened: antialiased)

        let scattered = withMark(columns: Array(stride(from: 45, to: 215, by: 22)), rows: [32])
        let blot = withMark(columns: Array(115...136), rows: Array(23...42))
        let offPath = withMark(columns: columns, rows: [5, 6, 7])
        for unrelated in [paper, scattered, blot, offPath] {
            rejects { _ = try FolioEvidence.rendering(blank: paper, drawn: unrelated, reopened: unrelated) }
            rejects { _ = try FolioEvidence.rendering(blank: paper, drawn: drawn, reopened: unrelated) }
        }
        var dots = paper
        for segment in 0..<8 {
            let start = 0.29 + Double(segment) * 0.0525
            let segmentColumns = (0..<width).filter { column in
                let x = FolioEvidence.Stroke.position(column).x
                return x >= start && x < start + 0.0525
            }
            for (offset, column) in segmentColumns.prefix(13).enumerated() {
                dots[(offset.isMultiple(of: 2) ? 25 : 39) * width + column] = 40
            }
        }
        precondition(dots.filter { $0 == 40 }.count == 104)
        rejects { _ = try FolioEvidence.rendering(blank: paper, drawn: dots, reopened: dots) }
        rejects { _ = try FolioEvidence.rendering(blank: paper, drawn: drawn, reopened: dots) }

        let shifted = withMark(columns: columns.map { $0 + 1 }, rows: [32, 33, 34])
        _ = try FolioEvidence.rendering(blank: paper, drawn: drawn, reopened: shifted)

        var softened = drawn
        for row in 31...33 { softened[row * width + 126] = 235 }
        _ = try FolioEvidence.rendering(blank: paper, drawn: softened, reopened: softened)
        print("PASS: archive and geometry-specific rendering evidence fixtures")
    }
}
