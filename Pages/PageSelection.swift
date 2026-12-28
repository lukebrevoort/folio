import Foundation

/// One displayed Pages selection. The serialized writer remains the only owner
/// of archives, paper metadata, the notebook index and its recovery records.
@MainActor
final class PageSelection {
    enum Action {
        case move(before: UUID?) // nil means the end
        case duplicate
        case trash
    }

    struct Copy: Equatable {
        let source, target: UUID
    }

    struct Removal: Equatable {
        let id: UUID
        let index: Int
    }

    struct Plan {
        let source: NotebookRoutes.Page
        let order: [UUID]
        let copies: [Copy]
        let removals: [Removal]

        /// Exact inverse for the owner of this trash receipt. Never replace
        /// later changes or restore from a different notebook. The writer must
        /// separately validate the current visit and durable trash generation.
        func restoredOrder(in book: UUID, remaining: [UUID]) -> [UUID]? {
            guard !removals.isEmpty, book == source.book, remaining == order else { return nil }
            var restored = remaining
            for removal in removals {
                guard restored.count >= removal.index, removal.index >= 0 else { return nil }
                restored.insert(removal.id, at: removal.index)
            }
            return restored == source.order ? restored : nil
        }
    }

    private let displayed: NotebookRoutes.Page
    private var selected = Set<UUID>()
    private var closed = false

    init?(displayed: NotebookRoutes.Page, fixedPages: Bool) {
        guard displayed.valid, !fixedPages else { return nil }
        self.displayed = displayed
    }

    var selection: [UUID] { displayed.order.filter(selected.contains) }

    @discardableResult
    func toggle(_ id: UUID) -> Bool {
        guard !closed, displayed.order.contains(id) else { return false }
        if !selected.insert(id).inserted { selected.remove(id) }
        return true
    }

    func cancel() {
        selected.removeAll()
        closed = true
    }

    /// Call synchronously inside the input fence with the owner's live
    /// committedLocation. Every attempt consumes the selection, even refusal.
    /// A proposal is not permission to write after an await.
    func finish(_ action: Action, current: NotebookRoutes.Location?,
                fixedPages: Bool, admitted: Bool) -> Plan? {
        defer { cancel() }
        guard !closed, !selected.isEmpty, admitted, !Task.isCancelled, !fixedPages,
              current == .page(displayed) else { return nil }
        let original = displayed.order
        var order = original.filter { !selected.contains($0) }
        var copies: [Copy] = []
        var removals: [Removal] = []
        switch action {
        case .move(let anchor):
            if let anchor {
                guard let slot = order.firstIndex(of: anchor) else { return nil }
                order.insert(contentsOf: selection, at: slot)
            } else {
                order.append(contentsOf: selection)
            }
        case .duplicate:
            // Fresh candidate IDs only. The owner must reserve each against
            // all archives, including trash, before copying any content.
            var used = Set(original)
            order.removeAll(keepingCapacity: true)
            for id in original {
                order.append(id)
                if selected.contains(id) {
                    let target = UUID()
                    guard used.insert(target).inserted else { return nil }
                    copies.append(Copy(source: id, target: target))
                    order.append(target)
                }
            }
        case .trash:
            guard !selected.contains(displayed.pageID) else { return nil }
            for (index, id) in original.enumerated() where selected.contains(id) {
                removals.append(Removal(id: id, index: index))
            }
        }
        // WriterNavigation.originalID derives the book key from the first page.
        guard order.first == original.first, order != original else { return nil }
        return Plan(source: displayed, order: order, copies: copies, removals: removals)
    }
}
