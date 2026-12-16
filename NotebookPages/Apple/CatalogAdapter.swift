import Foundation

/// The Exact module and the portable tests use this same serial lane. A release
/// may already be queued when a view is retired. Check ownership at execution.
@MainActor final class CatalogLane {
    private var tail: Task<Void, Never>?

    func enqueue(_ operation: @escaping @MainActor () async -> Void) {
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }
}

/// A direct demo owns a new subtree. No default InkNotebook is linked into its
/// module. The wire protocol is exactly the receiver's folio-catalog/1.
@MainActor final class CatalogAdapter {
    private typealias Refusal = CatalogReceiver.Refusal
    private let receiver: CatalogReceiver
    private let changed: @MainActor () -> Void
    private(set) var current: Surface?
    private var closed = false

    struct Owner: Equatable {
        let book, page, visit: String

        init(props: [String: String]) throws {
            guard let book = props["notebookId"], let page = props["pageId"], let visit = props["visitId"],
                  [book, page, visit].allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }),
                  props["inkTool"] == "pen", props["penColor"] == "#23272c", props["penWidth"] == "3.35"
            else { throw Refusal.invalid }
            self.book = book
            self.page = page
            self.visit = visit
        }
    }

    @MainActor final class Surface {
        let owner: Owner
        fileprivate let binding: CatalogReceiver.Surface
        fileprivate(set) var mounted = false
        var archive: Data { binding.archive }
        var revision: UInt64 { binding.revision }

        fileprivate init(_ owner: Owner, _ binding: CatalogReceiver.Surface) {
            self.owner = owner
            self.binding = binding
        }
    }

    init(bundleID: String?, appData: URL, blank: Data,
         validateArchive: @escaping @MainActor @Sendable (Data) throws -> Void,
         changed: @escaping @MainActor () -> Void) async throws {
        guard bundleID == "com.lukebrevoort.folio.ipaddemo", appData.isFileURL,
              try NotebookPages.check(appData, type: .typeDirectory) else { throw Refusal.invalid }
        let root = appData.appendingPathComponent("CatalogDemo-v1", isDirectory: false)
        if try !NotebookPages.check(root, type: .typeDirectory) {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        }
        self.changed = changed
        receiver = try await CatalogReceiver(appData: root, blank: blank, validateArchive: validateArchive)
    }

    func close() {
        closed = true
        current = nil
    }

    private func requireCurrent(_ surface: Surface) throws {
        guard !closed, current === surface else { throw Refusal.stale }
    }

    func prepare(_ owner: Owner) async throws -> Surface {
        guard !closed, current == nil else { throw Refusal.stale }
        let binding = try await receiver.prepareSurface(notebook: owner.book, page: owner.page, visitID: owner.visit)
        guard !closed else { throw Refusal.stale }
        let surface = Surface(owner, binding)
        current = surface
        return surface
    }

    func attached(_ surface: Surface, visibleStrokeCount: Int) async throws {
        try requireCurrent(surface)
        try await receiver.attached(surface.binding, visibleStrokeCount: visibleStrokeCount)
        try requireCurrent(surface)
        surface.mounted = true
        changed()
    }

    func detach(_ surface: Surface) async throws {
        try requireCurrent(surface)
        try await receiver.detach(surface.binding)
        try requireCurrent(surface)
        current = nil
        changed()
    }

    func retireForReplacement(_ surface: Surface) async throws {
        try requireCurrent(surface)
        try await receiver.retireForReplacement(surface.binding)
        try requireCurrent(surface)
        current = nil
        changed()
    }

    func capture(_ archive: Data, on surface: Surface, visibleStrokeCount: Int) async throws -> UUID {
        try requireCurrent(surface)
        let edit = try await receiver.capture(archive, on: surface.binding, visibleStrokeCount: visibleStrokeCount)
        try requireCurrent(surface)
        changed()
        return edit
    }

    @discardableResult
    func save(_ edit: UUID, on surface: Surface) async throws -> UInt64 {
        try requireCurrent(surface)
        defer { if !closed, current === surface { changed() } }
        let revision = try await receiver.save(edit, on: surface.binding) { [self] in
            !closed && current === surface
        }
        try requireCurrent(surface)
        return revision
    }

    /// A canvas fence is supplied by the host for one writer transition only.
    /// Never infer a fence, a mount or a tool grant from request fields.
    fileprivate func receive(_ packet: Data, settled: Surface?,
                             valid: CatalogReceiver.Admission) async throws -> Data {
        guard !closed else { throw Refusal.stale }
        let object = try JSONSerialization.jsonObject(with: packet) as? [String: Any]
        let action = object?["op"] as? String == "catalogAction"
        let lease = current === settled && settled?.mounted == true ? settled : nil
        let result = try await receiver.receive(packet, settled: lease?.binding) { [self] in
            !closed && valid() && (current == nil || current === lease)
        }
        guard !closed else { throw Refusal.stale }
        if action, object?["action"] as? String != "retry" {
            // The receiver only returns after a durable, confirmed transition.
            current = nil
        }
        return result
    }
}

/// A native view must hold its input fence throughout a writer request.
/// The view itself, the stored mark and the fence cannot come from JSON.
@MainActor protocol CatalogTransitionView: AnyObject, Sendable {
    func beginTransition() -> CatalogAdapter.Surface?
    var holdsTransition: Bool { get }
    func finishTransition()
}

/// The exact same queue, admission and reply path runs in the direct module
/// and in the Linux fixture. A session only opens on an initial state read.
@MainActor final class CatalogSession {
    private let open: @MainActor () async throws -> CatalogAdapter
    let lane = CatalogLane()
    private(set) var adapter: CatalogAdapter?
    private(set) var closed = false

    init(open: @escaping @MainActor () async throws -> CatalogAdapter) { self.open = open }

    func later(_ request: [String: Any], view: CatalogTransitionView?,
               reply: @escaping @MainActor (Data?) -> Void) {
        guard !closed, JSONSerialization.isValidJSONObject(request),
              let packet = try? JSONSerialization.data(withJSONObject: request)
        else { reply(nil); return }
        let initial = request.count == 1 && request["op"] as? String == "state"
        let writer = request["op"] as? String == "catalogAction" && request["book"] as? String != ""
        let lease = writer ? view?.beginTransition() : nil
        lane.enqueue { [self] in
            defer { if lease != nil { view?.finishTransition() } }
            do {
                guard !closed else { throw CatalogReceiver.Refusal.stale }
                if adapter == nil, initial {
                    let opened = try await open()
                    guard !closed else { throw CatalogReceiver.Refusal.stale }
                    adapter = opened
                }
                guard let adapter else { throw CatalogReceiver.Refusal.invalid }
                let response = try await adapter.receive(packet, settled: lease) { [self] in
                    !self.closed && (!writer || (lease != nil && view?.holdsTransition == true))
                }
                reply(closed ? nil : response)
            } catch { reply(nil) }
        }
    }

    func close() {
        closed = true
        // Do not discard pen captures already queued by the retiring canvas.
        // In-flight routes recheck closed before committing their position.
        lane.enqueue { [self] in adapter?.close() }
    }
}
