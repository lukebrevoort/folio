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
    private struct Index: Codable, Equatable {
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
    var active: UUID? { index.active }

    // Presentation tokens are local to this loaded notebook, never persisted.
    private let pageSession = UUID().uuidString
    private var pageRevision = 0

    struct OrganizerRequest {
        let session: String
        let revision: Int
        let source: UUID
        let target: UUID

        init?(_ request: [String: Any]) {
            guard request["op"] as? String == "openOrganizerPage",
                  let session = request["session"] as? String,
                  let revision = (request["revision"] as? String).flatMap(Int.init), revision >= 0,
                  let source = (request["source"] as? String).flatMap(UUID.init(uuidString:)),
                  let target = (request["page"] as? String).flatMap(UUID.init(uuidString:))
            else { return nil }
            self.session = session
            self.revision = revision
            self.source = source
            self.target = target
        }
    }

    enum OrganizerRefusal: Error { case stale }

    private func requireCurrent(_ request: OrganizerRequest) throws {
        try ensureSaved()
        guard request.session == pageSession, request.revision == pageRevision,
              request.source == active, contains(request.source), contains(request.target)
        else { throw OrganizerRefusal.stale }
    }

    func openFromOrganizer(_ request: OrganizerRequest, validate: (Data) throws -> Void) async throws {
        try requireCurrent(request)
        try await pages.openDurable(request.target, validate: validate)
        // The load can suspend and a late Pencil callback can stage new ink.
        try requireCurrent(request)
        try select(request.target)
        if request.target == request.source { pageRevision += 1 }
    }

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
        for id in ids where id != next.pendingCreation && !next.order.contains(id) { next.order.append(id) }
        if next.order.isEmpty {
            try await create(blank: blank)
            return
        }
        if next.active == nil { next.active = next.order.first }
        if next != index { try save(next) }
    }

    func create(blank: Data) async throws {
        try ensureSaved()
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
        if !pages.pendingPageIDs.isEmpty { throw InkNotebookError.unsavedInk }
    }

    func contains(_ id: UUID) -> Bool { index.order.contains(id) }

    func select(_ id: UUID) throws {
        try ensureSaved()
        var next = index
        next.active = id
        if next != index { try save(next) }
    }

    func updateTool(_ tool: PenSettings) throws {
        var next = index
        next.tool = tool
        if next != index { try save(next) }
    }

    func state(saving: Bool, canvasMounted: Bool = false, visibleStrokeCount: Int = 0) -> [String: Any] {
        let snapshot = active.flatMap(pages.snapshot(for:))
        let pending = !pages.pendingPageIDs.isEmpty
        return [
            "ready": true, "canvasMounted": canvasMounted, "visibleStrokeCount": visibleStrokeCount, "error": "",
            "pageSession": pageSession, "pageRevision": pageRevision,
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
        if next.active != index.active || next.order != index.order { pageRevision += 1 }
        if next.active != index.active { renewPaperSession() }
        index = next
    }
}
