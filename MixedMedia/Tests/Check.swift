import Foundation

@main
enum Check {
    static let page = OverlayPage(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
                                  width: 600, height: 800)
    static let other = UUID()
    static let ink = Data((0...255).map { UInt8($0) })
    static let archive = URL(fileURLWithPath: "ink/\(page.id).folio-page")
    static let original = URL(fileURLWithPath: "original.bin")
    static let overlay = URL(fileURLWithPath: "overlay.json")

    static func item(_ id: Int, owner: UUID = page.id, x: Int = 500, y: Int = 750,
                     width: Int = 100, height: Int = 50) -> OverlayItem {
        OverlayItem(id: UUID(uuidString: "10000000-0000-4000-8000-00000000000\(id)")!,
                    pageID: owner, x: x, y: y, width: width, height: height,
                    content: id == 1 ? .text("Margin note") : .rectangle)
    }

    static let text = item(1, x: 0, y: 0)
    static let box = item(2)
    static let pair = OverlaySnapshot(pageID: page.id, items: [text, box])
    static let single = OverlaySnapshot(pageID: page.id, items: [box])

    static func verifyInk(_ store: PageStore) async throws {
        let loaded = try await store.load(page.id)
        let current = try Data(contentsOf: archive)
        let baseline = try Data(contentsOf: original)
        precondition(loaded.id == page.id && loaded.ink == ink && current == baseline)
    }

    static func reject(_ expected: OverlayError, _ operation: () throws -> Void) throws {
        do {
            try operation()
            fatalError("Accepted invalid overlay, expected \(expected)")
        } catch let error as OverlayError {
            precondition(error == expected)
        }
    }

    static func negativeChecks() throws {
        try reject(.invalidPage) {
            _ = try PageOverlay(page: OverlayPage(id: page.id, width: 0, height: 800))
        }
        var session = try PageOverlay(page: page)
        try session.restore(pair)
        try session.remove(id: text.id)
        let invalid = [
            item(2, x: -1), item(2, y: -1), item(2, width: 0), item(2, height: -1),
            item(2, x: 501), item(2, y: 751), item(2, x: .max), item(2, height: .max)
        ]
        var cases: [(OverlaySnapshot, OverlayError)] = [
            (OverlaySnapshot(pageID: other, items: []), .wrongPage),
            (OverlaySnapshot(pageID: page.id, items: [text, item(2, owner: other)]), .wrongPage),
            (OverlaySnapshot(pageID: page.id, items: [text, item(1)]), .duplicateID)
        ]
        for item in invalid {
            cases.append((OverlaySnapshot(pageID: page.id, items: [text, item]), .outsidePage))
        }
        for (bad, reason) in cases {
            try reject(reason) { try session.restore(bad) }
            precondition(session.snapshot == single)
            let bytes = try JSONEncoder().encode(bad)
            try reject(reason) { _ = try PageOverlay(page: page, reopening: bytes) }
        }
        try session.remove(id: other)
        try session.restore(single)
        precondition(session.undo() && session.snapshot == pair && !session.undo())
        print("PASS invalid page, ownership, duplicate IDs, bounds and preserved undo")
    }

    static func main() async throws {
        let store = try PageStore(directory: URL(fileURLWithPath: "ink"))
        switch CommandLine.arguments.last {
        case "seed":
            _ = try await store.createIfMissing(id: page.id, ink: ink)
            try FileManager.default.copyItem(at: archive, to: original)
            var session = try PageOverlay(page: page)
            let empty = session.snapshot
            try session.restore(pair)
            precondition(session.snapshot == pair)
            try await verifyInk(store)
            precondition(session.undo() && session.snapshot == empty && !session.undo())
            try session.restore(pair)
            try JSONEncoder().encode(session.snapshot).write(to: overlay, options: .withoutOverwriting)
            try await verifyInk(store)
            print("PASS one undo removes the restored pair")
        case "reopen":
            var session = try PageOverlay(page: page, reopening: Data(contentsOf: overlay))
            precondition(session.snapshot == pair && !session.undo())
            try await verifyInk(store)
            try session.remove(id: text.id)
            precondition(session.snapshot == single)
            try await verifyInk(store)
            precondition(session.undo() && session.snapshot == pair && !session.undo())
            try session.remove(id: text.id)
            try session.restore(pair)
            precondition(session.snapshot == pair && session.undo() && session.snapshot == single)
            precondition(!session.undo())
            try session.remove(id: box.id)
            let saved = try JSONEncoder().encode(session.snapshot)
            let reopened = try PageOverlay(page: page, reopening: saved)
            precondition(reopened.snapshot.items.isEmpty && session.undo() && session.snapshot == single)
            try negativeChecks()
            try await verifyInk(store)
            print("PASS fresh process, stable IDs and order, remove/restore undo, 256 ink bytes")
        default:
            fatalError("Use MixedMedia/check.sh")
        }
    }
}
