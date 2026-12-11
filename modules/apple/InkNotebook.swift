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
    private let openedExistingIndex: Bool
    private var index: Index
    private let writeIndex: (Data, URL) throws -> Void
    var active: UUID? { index.active }
    private(set) var inLibrary = true

    // Navigation is session-only. The selected page remains the sole resume cursor.
    private var needsRecovery = false

    func showLibrary(pageID: UUID) throws {
        try ensureSaved()
        guard !inLibrary, pageID == active else { throw NavigationError.stalePage }
        inLibrary = true
    }

    func checkResume(validate: (Data) throws -> Void) async {
        guard let id = active, contains(id) else { needsRecovery = true; return }
        do {
            try await pages.openDurable(id, validate: validate)
            needsRecovery = false
        } catch {
            needsRecovery = true
        }
    }

    func enterWriter(pageID: UUID, recover: Bool = false, validate: (Data) throws -> Void) async throws {
        try ensureSaved()
        guard inLibrary, recover == needsRecovery, contains(pageID),
              recover || pageID == active else { throw NavigationError.stalePage }
        do {
            try await pages.openDurable(pageID, validate: validate)
        } catch {
            if inLibrary { needsRecovery = true }
            throw NavigationError.unavailable
        }
        try ensureSaved()
        guard inLibrary else { throw NavigationError.stalePage }
        if recover { try select(pageID) }
        needsRecovery = false
        inLibrary = false
    }

    enum NavigationError: Error { case stalePage, unavailable }

    func stageCapture(_ archive: Data, on id: UUID) -> InkPages.Edit? {
        guard let edit = pages.replace(archive, on: id) else { return nil }
        // A late detach callback must leave the retry affordance reachable.
        inLibrary = false
        return edit
    }

    init(directory: URL, writeIndex: @escaping (Data, URL) throws -> Void = {
        try $0.write(to: $1, options: .atomic)
    }) throws {
        self.writeIndex = writeIndex
        pages = try InkPages(directory: directory.appendingPathComponent("folio-pages", isDirectory: true))
        indexURL = directory.appendingPathComponent("folio-notebook.plist")
        do {
            index = try PropertyListDecoder().decode(Index.self, from: Data(contentsOf: indexURL))
            openedExistingIndex = true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            index = Index()
            openedExistingIndex = false
        }
    }

    struct EmptyCatalog: Error {}

    func resume(blank: Data) async throws {
        let ids = try await pages.list()
        var next = index
        for id in ids where id != next.pendingCreation && !next.order.contains(id) { next.order.append(id) }
        if next.order.isEmpty {
            // Interrupted first creation reserves a UUID before publishing any selection.
            let interrupted = index.pendingCreation != nil && index.active == nil
            guard !openedExistingIndex || interrupted else { throw EmptyCatalog() }
            try await create(blank: blank)
            return
        }
        // Missing selection requires explicit recovery. Never infer a different resume page.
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
            "ready": true, "inLibrary": inLibrary, "canvasMounted": canvasMounted, "visibleStrokeCount": visibleStrokeCount, "error": "",
            "pages": index.order.enumerated().map { ["id": $0.element.uuidString, "title": "Page \($0.offset + 1)"] },
            "active": inLibrary && needsRecovery ? "" : active?.uuidString ?? "",
            "tool": index.tool.reply, "dirty": pending, "failed": pending && !saving,
            "canUndo": snapshot?.canUndo ?? false, "canRedo": snapshot?.canRedo ?? false,
        ]
    }

    private func save(_ next: Index) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try writeIndex(encoder.encode(next), indexURL)
        index = next
    }
}
