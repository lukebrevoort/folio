import Foundation

/// A camera for a separately identified freeform board. All distances are points.
/// Keep PencilKit coordinates local to a stable drawing origin, independent of this camera.
struct FreeformViewport: Equatable {
    let board: UUID
    let size: CGSize
    let center: CGPoint
    let scale: CGFloat

    static let extent: CGFloat = 1_073_741_824
    static let scales: ClosedRange<CGFloat> = (1 / 16)...32

    private var midpoint: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }

    private static func valid(_ point: CGPoint) -> Bool {
        abs(point.x) <= extent && abs(point.y) <= extent
    }

    init?(board: UUID, size: CGSize, center: CGPoint = .zero, scale: CGFloat = 1) {
        guard (1...32768).contains(size.width), (1...32768).contains(size.height),
              Self.scales.contains(scale), Self.valid(center) else { return nil }
        // Refuse a partial camera at the precision boundary. Every visible point must map.
        guard abs(center.x) <= Self.extent - size.width / (2 * scale),
              abs(center.y) <= Self.extent - size.height / (2 * scale) else { return nil }
        self.board = board
        self.size = size
        self.center = center
        self.scale = scale
    }

    func viewPoint(_ world: CGPoint) -> CGPoint? {
        guard Self.valid(world) else { return nil }
        return CGPoint(x: (world.x - center.x) * scale + midpoint.x,
                       y: (world.y - center.y) * scale + midpoint.y)
    }

    func worldPoint(_ view: CGPoint) -> CGPoint? {
        let result = CGPoint(x: center.x + (view.x - midpoint.x) / scale,
                             y: center.y + (view.y - midpoint.y) / scale)
        return Self.valid(result) ? result : nil
    }

    /// Sample from the immutable gesture-start camera with absolute scale.
    /// A moving centroid combines pan and pinch. Drop nil samples and retain the last good view.
    func moving(from start: CGPoint, to end: CGPoint, scale next: CGFloat) -> Self? {
        let frame = CGRect(origin: .zero, size: size)
        guard frame.contains(start), frame.contains(end), Self.scales.contains(next),
              let anchor = worldPoint(start) else { return nil }
        let origin = CGPoint(x: anchor.x - (end.x - midpoint.x) / next,
                             y: anchor.y - (end.y - midpoint.y) / next)
        return Self(board: board, size: size, center: origin, scale: next)
    }

    func resized(to size: CGSize) -> Self? {
        Self(board: board, size: size, center: center, scale: scale)
    }

    /// A bounded sidecar payload. Only the board owner chooses where to commit these bytes.
    /// Persist the exact binary64 values, never a device size or transformed drawing.
    private static func header(_ board: UUID) -> Data {
        Data("folio-freeform-camera/1\n\(board.uuidString)\n".utf8)
    }

    var record: Data {
        var bytes = Self.header(board)
        for value in [center.x, center.y, scale] {
            var bits = Double(value).bitPattern.bigEndian
            withUnsafeBytes(of: &bits) { bytes.append(contentsOf: $0) }
        }
        return bytes
    }

    init?(record: Data, board: UUID, size: CGSize) {
        let prefix = Self.header(board)
        guard record.count == prefix.count + 24, record.starts(with: prefix) else { return nil }
        func value(_ slot: Int) -> CGFloat {
            let bytes = record.dropFirst(prefix.count + slot * 8).prefix(8)
            let bits = bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            return CGFloat(Double(bitPattern: bits))
        }
        self.init(board: board, size: size, center: CGPoint(x: value(0), y: value(1)), scale: value(2))
    }

    struct Crop: Equatable {
        let world: CGRect
        let width: Int
        let height: Int
        let pixelsPerPoint: Int
    }

    /// Supply stroke-inclusive world bounds for one board. Round outwards on a global pixel grid.
    /// Ignore empty marks, refuse malformed or oversized exports before allocating a bitmap.
    static func crop<S: Sequence>(_ marks: S, pixelsPerPoint: Int) -> Crop? where S.Element == CGRect {
        guard [1, 2, 4, 8].contains(pixelsPerPoint) else { return nil }
        var left = extent, top = extent, right = -extent, bottom = -extent
        for mark in marks {
            let w = mark.size.width, h = mark.size.height
            guard valid(mark.origin), w >= 0, h >= 0, w <= 2 * extent, h <= 2 * extent,
                  mark.maxX <= extent, mark.maxY <= extent else { return nil }
            if w == 0 || h == 0 { continue }
            guard mark.maxX > mark.minX, mark.maxY > mark.minY else { return nil }
            left = min(left, mark.minX)
            top = min(top, mark.minY)
            right = max(right, mark.maxX)
            bottom = max(bottom, mark.maxY)
        }
        let density = CGFloat(pixelsPerPoint)
        let x = floor(left * density), y = floor(top * density)
        let width = Int(ceil(right * density) - x)
        let height = Int(ceil(bottom * density) - y)
        guard (1...8192).contains(width), (1...8192).contains(height),
              width * height <= 16_777_216 else { return nil }
        return Crop(world: CGRect(x: x / density, y: y / density,
                                  width: CGFloat(width) / density, height: CGFloat(height) / density),
                    width: width, height: height, pixelsPerPoint: pixelsPerPoint)
    }
}

/// One owner per opened board, called serially off the UI thread. Tokens are local to that open.
/// Failed replacement leaves the prior acknowledgement and retry token intact.
final class FreeformCameraCommit {
    private var writing = false
    private(set) var saved: FreeformViewport
    private(set) var ticket = UUID()

    init(_ saved: FreeformViewport) {
        self.saved = saved
    }

    func commit(_ next: FreeformViewport, ticket expected: UUID,
                replace: (Data) throws -> Void) rethrows -> Bool {
        guard !writing, expected == ticket, next.board == saved.board else { return false }
        writing = true
        defer { writing = false }
        try replace(next.record)
        saved = next
        ticket = UUID()
        return true
    }
}
