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

enum InkNotebookError: Error { case unsavedInk }

@MainActor
final class InkNotebook {
    struct Deleted: Codable, Equatable {
        let generation: UUID
        let before, remaining: [UUID]
    }

    private struct Index: Codable, Equatable {
        // Only writable books explicitly adopted by the Pages transaction
        // use authoritative membership. Legacy notebook discovery is unchanged.
        var orderOwner: UUID?
        var orderGeneration: UUID?
        var deleted: Deleted?
        var order: [UUID] = []
        var active: UUID?
        var pendingCreation: UUID?
        var tool: PenSettings = .initial
    }

    let pages: InkPages
    private let indexURL: URL
    // Paper metadata shares the notebook writer and its selection lifetime.
    var paperDirectory: URL { indexURL.deletingLastPathComponent() }
    private(set) var paperSession = UUID()
    func renewPaperSession() { paperSession = UUID() }

    private var index: Index
    private let writeIndex: (Data, URL) throws -> Void
    private(set) var orderUncertain = false
    func fenceOrder() { orderUncertain = true }
    var active: UUID? { orderUncertain ? nil : index.active }
    var orderOwner: UUID? { index.orderOwner }
    var orderGeneration: UUID? { index.orderGeneration }

    func bindOrder(to book: UUID) throws {
        try ensureSaved()
        guard canChangeOrder, index.orderOwner == nil || index.orderOwner == book else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if index.orderOwner == nil {
            var next = index
            next.orderOwner = book
            try save(next)
        }
    }

    var deleted: Deleted? { index.deleted }
    var canChangeOrder: Bool { !orderUncertain && index.pendingCreation == nil }

    // Sole commit point. Never expose the new active surface before the
    // matching catalog checkpoint is durable. Uncertain writes require reopen.
    func installOrder(_ order: [UUID], generation: UUID, tombstone: Deleted?,
                      publish: () throws -> Void) throws {
        try ensureSaved()
        guard canChangeOrder, orderOwner != nil, let id = active, order.contains(id),
              Set(order).count == order.count, order.first == firstPageID else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var next = index
        next.order = order
        next.orderGeneration = generation
        next.deleted = tombstone
        orderUncertain = true
        try writeIndex(PropertyListEncoder().encode(next), indexURL)
        try publish()
        index = next
        renewPaperSession()
        orderUncertain = false
    }
    var firstPageID: UUID? { index.order.first }

    init(directory: URL, writeIndex: @escaping (Data, URL) throws -> Void = {
        try $0.write(to: $1, options: .atomic)
    }) throws {
        self.writeIndex = writeIndex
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
        guard !orderUncertain else { throw InkNotebookError.unsavedInk }
        if next.orderOwner != nil {
            // Unlisted files include interrupted copies and recoverable trash.
            guard !next.order.isEmpty, Set(next.order).isSubset(of: ids) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        } else {
            guard next.deleted == nil, next.orderGeneration == nil else {
                throw CocoaError(.fileReadCorruptFile)
            }
            for id in ids where id != next.pendingCreation && !next.order.contains(id) { next.order.append(id) }
        }
        if next.order.isEmpty {
            try await create(blank: blank)
            return
        }
        if next.active == nil { next.active = next.order.first }
        if next != index { try save(next) }
    }

    func create(blank: Data) async throws {
        try ensureSaved()
        guard index.deleted == nil else { throw InkNotebookError.unsavedInk }
        let id = index.pendingCreation ?? UUID()
        if index.pendingCreation == nil {
            var reserved = index
            reserved.pendingCreation = id
            try save(reserved)
        }
        try await pages.prepareCreation(id: id, archive: blank)
        try ensureSaved()
        var next = index
        next.order.append(id)
        next.active = id
        next.pendingCreation = nil
        try save(next)
    }

    func ensureSaved() throws {
        if orderUncertain || !pages.pendingPageIDs.isEmpty { throw InkNotebookError.unsavedInk }
    }

    func contains(_ id: UUID) -> Bool { index.order.contains(id) }

    func select(_ id: UUID) throws {
        try ensureSaved()
        var next = index
        next.active = id
        if next != index { try save(next) }
    }

    func updateTool(_ tool: PenSettings) throws {
        guard !orderUncertain else { throw InkNotebookError.unsavedInk }
        var next = index
        next.tool = tool
        if next != index { try save(next) }
    }

    func state(saving: Bool, canvasMounted: Bool = false, visibleStrokeCount: Int = 0) -> [String: Any] {
        if orderUncertain {
            return ["ready": false, "canvasMounted": false, "visibleStrokeCount": 0, "error": "Reopen notebook",
                    "active": "", "pages": [], "dirty": false, "failed": true, "canUndo": false, "canRedo": false,
                    "tool": index.tool.reply]
        }
        let snapshot = active.flatMap(pages.snapshot(for:))
        let pending = !pages.pendingPageIDs.isEmpty
        return [
            "ready": true, "canvasMounted": canvasMounted, "visibleStrokeCount": visibleStrokeCount, "error": "",
            "pages": index.order.enumerated().map { ["id": $0.element.uuidString, "title": "Page \($0.offset + 1)"] },
            "active": active?.uuidString ?? "",
            "tool": index.tool.reply, "dirty": pending, "failed": pending && !saving,
            "canUndo": snapshot?.canUndo ?? false, "canRedo": snapshot?.canRedo ?? false,
        ]
    }

    private func save(_ next: Index) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try writeIndex(encoder.encode(next), indexURL)
        if next.active != index.active { renewPaperSession() }
        index = next
    }
}
