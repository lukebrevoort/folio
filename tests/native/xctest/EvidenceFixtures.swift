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

        let paper = [UInt8](repeating: 250, count: 128)
        let drawn = Array(repeating: UInt8(40), count: 12) + paper.dropFirst(12)
        let other = paper.dropLast(12) + Array(repeating: UInt8(40), count: 12)
        let (marked, restored) = try FolioEvidence.rendering(blank: paper, drawn: drawn, reopened: drawn)
        precondition(marked == 12 && restored == 12)
        rejects { _ = try FolioEvidence.rendering(blank: paper, drawn: paper, reopened: paper) }
        rejects { _ = try FolioEvidence.rendering(blank: paper, drawn: drawn, reopened: paper) }
        rejects { _ = try FolioEvidence.rendering(blank: paper, drawn: drawn, reopened: Array(other)) }
        print("PASS: archive and rendering evidence fixtures")
    }
}
