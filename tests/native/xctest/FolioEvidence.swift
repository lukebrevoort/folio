import Foundation

struct FolioEvidence: Equatable {
    let active: UUID
    let revision: UInt64
    let ink: Data

    private struct Index: Decodable {
        let order: [UUID]
        let active: UUID
        let pendingCreation: UUID?
    }

    private struct Page: Decodable {
        let format: Int
        let id: UUID
        let revision: UInt64
        let ink: Data
    }

    enum Invalid: Error { case index, page, missingCommit, reopenedMismatch, rendering }

    static func read(_ store: URL) throws -> Self {
        let decoder = PropertyListDecoder()
        let index = try decoder.decode(Index.self, from: Data(contentsOf:
            store.appendingPathComponent("folio-notebook.plist")))
        guard index.order == [index.active], index.pendingCreation == nil else { throw Invalid.index }
        let file = store.appendingPathComponent("folio-pages").appendingPathComponent(
            index.active.uuidString).appendingPathExtension("folio-page")
        let page = try decoder.decode(Page.self, from: Data(contentsOf: file))
        guard page.format == 1, page.id == index.active, !page.ink.isEmpty else { throw Invalid.page }
        return Self(active: page.id, revision: page.revision, ink: page.ink)
    }

    func requireCommit(after blank: Self, strokeCount: Int) throws {
        guard active == blank.active, revision > blank.revision, ink != blank.ink, strokeCount == 1
        else { throw Invalid.missingCommit }
    }

    func requireReopen(of saved: Self, strokeCount: Int) throws {
        guard self == saved, strokeCount == 1 else { throw Invalid.reopenedMismatch }
    }

    enum Stroke {
        static let startX = 0.25
        static let endX = 0.75
        static let y = 0.50
        static let cropX = 0.18
        static let cropY = 0.43
        static let cropWidth = 0.64
        static let cropHeight = 0.14
        static let width = 256
        static let height = 64

        static func position(_ index: Int) -> (x: Double, y: Double) {
            (cropX + (Double(index % width) + 0.5) / Double(width) * cropWidth,
             cropY + (Double(index / width) + 0.5) / Double(height) * cropHeight)
        }
    }

    static func rendering(blank: [UInt8], drawn: [UInt8], reopened: [UInt8]) throws -> (Int, Int) {
        guard blank.count == Stroke.width * Stroke.height,
              blank.count == drawn.count, drawn.count == reopened.count else { throw Invalid.rendering }

        func darkened(_ image: [UInt8]) -> Set<Int> {
            Set(blank.indices.filter { Int(blank[$0]) - Int(image[$0]) >= 20 })
        }
        func onPath(_ index: Int) -> Bool {
            let (x, y) = Stroke.position(index)
            return x >= Stroke.startX - 0.015 && x <= Stroke.endX + 0.015 && abs(y - Stroke.y) <= 0.025
        }
        func spansStroke(_ pixels: Set<Int>) -> Bool {
            // Ignore the rounded endpoints. Demand distinct columns in each
            // segment of the interior, so a concentrated blot cannot pass.
            let margin = 0.04
            let start = Stroke.startX + margin
            let end = Stroke.endX - margin
            let segments = 8
            var columns = Array(repeating: Set<Int>(), count: segments)
            for index in pixels {
                let x = Stroke.position(index).x
                if x >= start && x < end {
                    let segment = min(segments - 1, Int((x - start) / (end - start) * Double(segments)))
                    columns[segment].insert(index % Stroke.width)
                }
            }
            let expectedColumns = (end - start) / Stroke.cropWidth * Double(Stroke.width) / Double(segments)
            return columns.allSatisfy { Double($0.count) >= expectedColumns * 0.60 }
        }

        func neighbors(_ index: Int) -> [Int] {
            let x = index % Stroke.width
            let y = index / Stroke.width
            return (max(0, y - 1)...min(Stroke.height - 1, y + 1)).flatMap { row in
                (max(0, x - 1)...min(Stroke.width - 1, x + 1)).map { row * Stroke.width + $0 }
            }
        }
        func connectedStroke(in image: [UInt8], strong: Set<Int>) -> Set<Int> {
            // Faint edge pixels can connect dark pixels for antialiasing,
            // but only strong pixels contribute to span or overlap.
            var remaining = Set(blank.indices.filter {
                onPath($0) && Int(blank[$0]) - Int(image[$0]) >= 10
            })
            while let seed = remaining.popFirst() {
                var component = [seed]
                var cursor = 0
                while cursor < component.count {
                    for neighbor in neighbors(component[cursor]) {
                        if let connected = remaining.remove(neighbor) { component.append(connected) }
                    }
                    cursor += 1
                }
                let visible = strong.intersection(component)
                if visible.count * 10 >= strong.count * 9 && spansStroke(visible) {
                    return visible
                }
            }
            return []
        }

        let drawnDark = darkened(drawn)
        let reopenedDark = darkened(reopened)
        let marked = connectedStroke(in: drawn, strong: drawnDark)
        let reopenedMarked = connectedStroke(in: reopened, strong: reopenedDark)
        // Compare connected components with at most one resampled pixel of drift.
        let restored = Set(marked.filter { index in
            neighbors(index).contains { reopenedMarked.contains($0) }
        })
        guard !reopenedMarked.isEmpty, spansStroke(restored),
              restored.count * 10 >= marked.count * 8,
              reopenedDark.count * 10 <= drawnDark.count * 12 else { throw Invalid.rendering }
        return (marked.count, restored.count)
    }
}
