import Foundation

struct PenSettings: Codable, Equatable {
    let color: String
    let width: Double
    let custom: [String]
    let recents: [String]

    static let initial = Self(color: "#23272c", width: 3.35, custom: [], recents: [])

    static func rgb(_ color: String) -> UInt32? {
        let digits = color.dropFirst()
        guard color.first == "#", digits.utf8.count == 6,
              digits.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return UInt32(digits, radix: 16)
    }

    init?(request: Any?) {
        guard let object = request as? [String: Any],
              let color = object["color"] as? String, Self.rgb(color) != nil,
              let width = object["width"] as? Double, (0.5...12).contains(width),
              let custom = object["custom"] as? [String], custom.allSatisfy({ Self.rgb($0) != nil }),
              let recents = object["recents"] as? [String], recents.allSatisfy({ Self.rgb($0) != nil })
        else { return nil }
        self.init(color: color, width: width, custom: custom, recents: recents)
    }

    private init(color: String, width: Double, custom: [String], recents: [String]) {
        self.color = color
        self.width = width
        self.custom = custom
        self.recents = recents
    }

    var reply: [String: Any] { ["color": color, "width": width, "custom": custom, "recents": recents] }
}

@MainActor
final class InkNotebook {
    private struct Index: Codable, Equatable {
        var order: [UUID] = []
        var active: UUID?
        var tool: PenSettings = .initial
    }

    let pages: InkPages
    private let indexURL: URL
    private var index: Index
    var active: UUID? { index.active }

    init(directory: URL) throws {
        pages = try InkPages(directory: directory.appendingPathComponent("folio-pages", isDirectory: true))
        indexURL = directory.appendingPathComponent("folio-notebook.plist")
        do {
            index = try PropertyListDecoder().decode(Index.self, from: Data(contentsOf: indexURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            index = Index()
        }
    }

    func resume(blank: Data) async throws {
        let ids = try await pages.list()
        var next = index
        for id in ids where !next.order.contains(id) { next.order.append(id) }
        if next.order.isEmpty { next.order.append(try await pages.create(archive: blank)) }
        if next.active == nil { next.active = next.order.first }
        if next != index { try save(next) }
    }

    func create(blank: Data) async throws {
        let id = try await pages.create(archive: blank)
        var next = index
        next.order.append(id)
        next.active = id
        try save(next)
    }

    func contains(_ id: UUID) -> Bool { index.order.contains(id) }

    func select(_ id: UUID) throws {
        var next = index
        next.active = id
        if next != index { try save(next) }
    }

    func updateTool(_ tool: PenSettings) throws {
        var next = index
        next.tool = tool
        if next != index { try save(next) }
    }

    func state(saving: Bool) -> [String: Any] {
        let snapshot = active.flatMap(pages.snapshot(for:))
        let pending = snapshot?.pending ?? false
        return [
            "ready": true, "error": "",
            "pages": index.order.enumerated().map { ["id": $0.element.uuidString, "title": "Page \($0.offset + 1)"] },
            "active": active?.uuidString ?? "",
            "tool": index.tool.reply, "dirty": pending, "failed": pending && !saving,
            "canUndo": snapshot?.canUndo ?? false, "canRedo": snapshot?.canRedo ?? false,
        ]
    }

    private func save(_ next: Index) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(next).write(to: indexURL, options: .atomic)
        index = next
    }
}
