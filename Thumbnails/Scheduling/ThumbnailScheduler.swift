import Foundation

/// One per OrganizerPresentation. Only the existing ThumbnailSlot may draw or publish.
/// Bind on mount, release the returned token on reuse, and retire before switching books.
@MainActor
final class ThumbnailScheduler {
    private struct Binding {
        let id: UUID
        let start: () -> Task<Void, Never>?
        let clear: () -> Void
    }

    private let source: NotebookRoutes.Page
    private weak var book: ThumbnailBook?
    private let priority: [UUID]
    private var bindings: [UUID: Binding] = [:]
    private var visible = Set<UUID>()
    private var submitted = Set<UUID>()
    private var retired = false
    private var worker: Task<Void, Never>?

    init?(source: NotebookRoutes.Page, book: ThumbnailBook) {
        guard source.valid, let index = source.order.firstIndex(of: source.pageID),
              source.book == book.id, source.session == book.session else { return nil }
        self.book = book
        self.source = source
        priority = source.order.indices.sorted {
            (abs($0 - index), $0) < (abs($1 - index), $1)
        }.map { source.order[$0] }
        guard live else { return nil }
    }

    private var live: Bool {
        guard !retired, let book, book.writer.paperSession == source.session,
              book.writer.active == source.pageID,
              let saved = book.writer.pages.snapshot(for: source.pageID) else { return false }
        return !saved.pending && saved.revision == source.revision
    }

    /// Pages uses 8pt top padding and 80pt cards with an 8pt row gap.
    /// Use the actual clamped scroll offset, not the requested opening offset.
    func update(scrollTop: Double, clientHeight: Double, columns: Int) {
        guard scrollTop.isFinite, clientHeight.isFinite, clientHeight > 0,
              (1...6).contains(columns) else { update(visible: []); return }
        let bottom = scrollTop + clientHeight
        let rows = source.order.enumerated().compactMap { index, page -> UUID? in
            let top = 8 + Double(index / columns) * 88
            return top < bottom && top + 80 > scrollTop ? page : nil
        }
        update(visible: Set(rows))
    }

    /// Feed a complete window, including an empty set when Pages closes.
    /// A stale presentation must never replace the new presentation's window.
    func update(visible pages: Set<UUID>) {
        guard live else { retire(); return }
        let departed = submitted.subtracting(pages)
        visible = pages
        submitted.subtract(departed)
        for page in departed { bindings[page]?.clear() }
        schedule()
    }

    /// Use a distinct slot per tile. current must retain the original owner,
    /// stamp, page and visit checks. Capture the owner and image weakly.
    func bind<T: Sendable>(_ page: UUID, slot: ThumbnailSlot,
                           current: @escaping @MainActor () -> ThumbnailBook?,
                           draw: @escaping @Sendable (ThumbnailRequest, Data) throws -> T,
                           display: @escaping @MainActor (T?) -> Void) -> UUID? {
        guard live, source.order.contains(page), current() === book else { return nil }
        let id = UUID()
        bindings.removeValue(forKey: page)?.clear()
        submitted.remove(page)
        slot.cancel()
        display(nil)
        bindings[page] = Binding(id: id, start: { [weak self] in
            slot.show(page, current: { [weak self] in
                guard let self, self.live, self.visible.contains(page),
                      self.bindings[page]?.id == id, current() === self.book else { return nil }
                return self.book
            }, draw: draw, display: display)
        }, clear: {
            slot.cancel()
            display(nil)
        })
        schedule()
        return id
    }

    func release(_ page: UUID, id: UUID) {
        guard bindings[page]?.id == id else { return }
        submitted.remove(page)
        bindings.removeValue(forKey: page)?.clear()
    }

    func retire() {
        retired = true
        visible.removeAll()
        submitted.removeAll()
        let old = bindings
        bindings.removeAll()
        for binding in old.values { binding.clear() }
    }

    // Coalesce synchronous mounts. Never submit the next raster until the
    // last task has exited, even when its slot was cancelled mid-draw.
    private func schedule() {
        guard worker == nil, !retired else { return }
        worker = Task { [weak self] in
            while let task = self?.next() { await task.value }
            self?.worker = nil
        }
    }

    private func next() -> Task<Void, Never>? {
        guard live else { retire(); return nil }
        // Once selection scrolls away, start at the top of the window.
        // Distance from a later offscreen selection would put that row last.
        let order = visible.contains(source.pageID) ? priority : source.order
        for page in order where visible.contains(page) && !submitted.contains(page) {
            guard let binding = bindings[page] else { continue }
            submitted.insert(page)
            if let task = binding.start() { return task }
        }
        return nil
    }

    func waitForIdle() async { await worker?.value }
}
