import Foundation

@main
enum Check {
    typealias Camera = FreeformViewport
    static let board = UUID()
    static let size = CGSize(width: 1024, height: 768)

    static func main() throws {
        var worst: CGFloat = 0
        var count = 0
        for x: CGFloat in [-1e9, -203.75, 0, 400.5, 1e9] {
            for zoom: CGFloat in [0.0625, 0.7, 1, 3.4, 32] {
                let camera = Camera(board: board, size: size, center: CGPoint(x: x, y: -x), scale: zoom)!
                for i in 0..<100 {
                    let start = CGPoint(x: i * 7 + 12, y: i * 5 + 1)
                    let end = CGPoint(x: 1000 - i * 3, y: 740 - i * 4)
                    let world = camera.worldPoint(start)!
                    let next: CGFloat = [zoom, 0.0625, 1.21, 32][i % 4]
                    let moved = camera.moving(from: start, to: end, scale: next)!
                    let rotated = moved.resized(to: CGSize(width: 768, height: 1024))!
                    let restored = Camera(record: moved.record, board: board, size: rotated.size)!
                    precondition(rotated == restored && moved.record == restored.record)
                    precondition(restored.worldPoint(CGPoint(x: 384, y: 512)) == moved.center)
                    let point = restored.viewPoint(world)!
                    let error = max(abs(point.x - (end.x - 128)), abs(point.y - (end.y + 128)))
                    worst = max(error, worst)
                    count += 1
                }
            }
        }
        precondition(worst < 0.00001)
        print("PASS", count, "anchor, rotation and reopen cases. Maximum view error", worst)
        try storage()
        bounds()
        crops()
    }

    static func storage() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let paged = root.appendingPathComponent("folio-notebook.plist")
        let sentinel = Data([1, 2, 3, 4])
        try sentinel.write(to: paged)
        let camera = Camera(board: board, size: size, center: CGPoint(x: -11, y: 302.25))!
        let url = root.appendingPathComponent(board.uuidString + ".camera")
        try camera.record.write(to: url, options: .atomic)
        let updated = camera.moving(from: .zero, to: CGPoint(x: 120, y: 41), scale: 2)!
        let owner = FreeformCameraCommit(camera)
        let ticket = owner.ticket
        let other = Camera(board: UUID(), size: size)!
        precondition(!owner.commit(other, ticket: ticket) { _ in preconditionFailure() })
        let blocked = root.appendingPathComponent("blocked")
        try sentinel.write(to: blocked)
        do {
            _ = try owner.commit(updated, ticket: ticket) { bytes in
                try bytes.write(to: blocked.appendingPathComponent("stage"), options: .atomic)
            }
            preconditionFailure("expected file in place of directory")
        } catch {
            precondition(owner.saved == camera && owner.ticket == ticket)
        }
        let previous = try Data(contentsOf: url)
        precondition(Camera(record: previous, board: board, size: size) == camera)
        let accepted = try owner.commit(updated, ticket: ticket) { bytes in
            precondition(!owner.commit(camera, ticket: ticket) { _ in preconditionFailure() })
            try bytes.write(to: url, options: .atomic)
        }
        precondition(accepted && owner.saved == updated && owner.ticket != ticket)
        precondition(!owner.commit(camera, ticket: ticket) { _ in preconditionFailure() })
        let reopened = FreeformCameraCommit(updated)
        precondition(!reopened.commit(camera, ticket: owner.ticket) { _ in preconditionFailure() })
        let saved = try Data(contentsOf: url)
        precondition(Camera(record: saved, board: board, size: size) == updated)
        precondition(Camera(record: saved, board: UUID(), size: size) == nil)
        for n in 0..<saved.count {
            precondition(Camera(record: saved.prefix(n), board: board, size: size) == nil)
        }
        var bad = saved
        bad[0] ^= 1
        precondition(Camera(record: bad, board: board, size: size) == nil)
        bad = saved
        bad.replaceSubrange((saved.count - 8)..<saved.count, with: repeatElement(UInt8(255), count: 8))
        precondition(Camera(record: bad, board: board, size: size) == nil)
        precondition(Camera(record: saved + sentinel, board: board, size: size) == nil)
        let untouched = try Data(contentsOf: paged)
        precondition(untouched == sentinel)
        print("PASS", saved.count, "truncations, malformed records, wrong identity, failed staging and retry")
    }

    static func bounds() {
        let edge = Camera.extent - 512
        let camera = Camera(board: board, size: size, center: CGPoint(x: edge, y: 0))!
        precondition(camera.moving(from: CGPoint(x: 1, y: 1), to: .zero, scale: 1) == nil)
        precondition(camera.resized(to: CGSize(width: 1025, height: 768)) == nil)
        for bad: CGFloat in [.nan, .infinity, -.infinity, .greatestFiniteMagnitude, -.greatestFiniteMagnitude] {
            let point = CGPoint(x: bad, y: 0)
            precondition(camera.worldPoint(point) == nil && camera.viewPoint(point) == nil)
            precondition(camera.moving(from: .zero, to: point, scale: 1) == nil)
            precondition(Camera.crop([CGRect(origin: point, size: size)], pixelsPerPoint: 1) == nil)
            precondition(Camera.crop([CGRect(x: 0, y: 0, width: bad, height: 1)], pixelsPerPoint: 1) == nil)
        }
        for bad: CGFloat in [0, -1, CGFloat(0.0625).nextDown, CGFloat(32).nextUp, .infinity, .nan] {
            precondition(camera.moving(from: .zero, to: .zero, scale: bad) == nil)
        }
        for width: CGFloat in [0, -1, 32769, .nan, .infinity] {
            precondition(camera.resized(to: CGSize(width: width, height: 10)) == nil)
        }
        print("PASS world limits, invalid coordinates, dimensions and scale")
    }

    static func crops() {
        let a = CGRect(x: -2.25, y: -1.125, width: 1, height: 1)
        let b = CGRect(x: 3, y: 4, width: 0.625, height: 1.5)
        let crop = Camera.crop([a, b], pixelsPerPoint: 2)!
        precondition(crop.world == CGRect(x: -2.5, y: -1.5, width: 6.5, height: 7))
        precondition(crop.width == 13 && crop.height == 14)
        for density in [1, 2, 4, 8] {
            let plan = Camera.crop([b, a, b, .zero], pixelsPerPoint: density)!
            precondition(plan == Camera.crop([a, b], pixelsPerPoint: density))
            precondition(plan.world.contains(a) && plan.world.contains(b))
        }
        for bad in [0, -1, 3, Int.max] {
            precondition(Camera.crop([a], pixelsPerPoint: bad) == nil)
        }
        precondition(Camera.crop([], pixelsPerPoint: 1) == nil)
        precondition(Camera.crop([.zero], pixelsPerPoint: 2) == nil)
        for (w, h, allowed) in [(8192, 1, true), (8193, 1, false), (4096, 4096, true),
                                (4096, 4097, false), (-1, 10, false)] {
            let rect = CGRect(x: -1000000000, y: 0, width: w, height: h)
            precondition((Camera.crop([rect], pixelsPerPoint: 1) != nil) == allowed)
        }
        print("PASS outward crop, permutation, duplicates, empty, dimension and pixel limits")
    }
}
