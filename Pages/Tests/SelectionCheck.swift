import Foundation

@main @MainActor
struct SelectionCheck {
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let writer = try InkNotebook(directory: directory)
        for i in 1...5 { try await writer.create(blank: Data([UInt8(i)])) }
        let navigation = try WriterNavigation(writer: writer, settled: { true }, decode: { _ in })
        guard case .page(let page)? = navigation.committedLocation else { fatalError("no saved page") }
        let ids = page.order
        precondition(ids.count == 5 && ids.last == page.pageID)
        func files() throws -> [String: Data] {
            let paths = FileManager.default.subpaths(atPath: directory.path)!
            var bytes = [String: Data]()
            for path in paths where path.hasSuffix(".folio-page") || path.hasSuffix(".plist") {
                bytes[path] = try Data(contentsOf: directory.appendingPathComponent(path))
            }
            return bytes
        }
        let seed = try files()
        precondition(seed.count == 6)
        func selection(_ chosen: [UUID]) -> PageSelection {
            let draft = PageSelection(displayed: page, fixedPages: false)!
            for id in chosen.reversed() { precondition(draft.toggle(id)) }
            precondition(draft.selection == chosen)
            return draft
        }
        for bits in 1..<32 {
            let chosen = ids.indices.filter { bits & (1 << $0) != 0 }.map { ids[$0] }
            let neighbors = ids.filter { !chosen.contains($0) }
            func finish(_ action: PageSelection.Action) -> PageSelection.Plan? {
                selection(chosen).finish(action, current: navigation.committedLocation,
                                         fixedPages: false, admitted: true)
            }
            let copied = finish(.duplicate)!
            precondition(copied.copies.map(\.source) == chosen && copied.removals.isEmpty)
            precondition(copied.order.filter(ids.contains) == ids && copied.source == page)
            precondition(Set(copied.order).count == ids.count + chosen.count)
            for copy in copied.copies {
                precondition(!ids.contains(copy.target))
                precondition(copied.order[copied.order.firstIndex(of: copy.source)! + 1] == copy.target)
            }
            let deleted = finish(.trash)
            if chosen.contains(ids[0]) || chosen.contains(page.pageID) {
                precondition(deleted == nil)
            } else {
                let plan = deleted!
                precondition(plan.order == neighbors && plan.removals.map(\.id) == chosen)
                precondition(plan.restoredOrder(in: page.book, remaining: neighbors) == ids)
                precondition(plan.restoredOrder(in: UUID(), remaining: neighbors) == nil)
                precondition(plan.restoredOrder(in: page.book, remaining: neighbors.reversed()) == nil)
            }
            for anchor in ids.map(Optional.some) + [nil] {
                let moved = finish(.move(before: anchor))
                if let anchor, chosen.contains(anchor) {
                    precondition(moved == nil)
                    continue
                }
                let slot = anchor.flatMap { neighbors.firstIndex(of: $0) } ?? neighbors.count
                let target = Array(neighbors.prefix(slot)) + chosen + Array(neighbors.dropFirst(slot))
                if target == ids || target.first != ids.first {
                    precondition(moved == nil)
                } else {
                    precondition(moved?.order == target && moved?.source == page)
                    precondition(moved?.copies.isEmpty == true && moved?.removals.isEmpty == true)
                }
            }
        }
        let after = try files()
        precondition(after == seed && navigation.committedLocation == .page(page))
        print("PASS 31 selections, 186 move targets, copies, trash inverses, all five files and index unchanged")

        func reject(_ draft: PageSelection, _ current: NotebookRoutes.Location?,
                    fixed: Bool = false, admitted: Bool = true) {
            precondition(draft.finish(.duplicate, current: current, fixedPages: fixed, admitted: admitted) == nil)
            precondition(!draft.toggle(ids[0]) && draft.selection.isEmpty)
        }
        let one = [ids[1]]
        let cancelled = selection(one)
        cancelled.cancel()
        reject(cancelled, .page(page))
        let empty = selection(one)
        precondition(!empty.toggle(UUID()) && empty.toggle(ids[1]))
        reject(empty, .page(page))
        let used = selection(one)
        precondition(used.finish(.duplicate, current: .page(page), fixedPages: false, admitted: true) != nil)
        reject(used, .page(page))
        reject(selection(one), .page(page), fixed: true)
        reject(selection(one), .page(page), admitted: false)
        precondition(PageSelection(displayed: page, fixedPages: true) == nil)
        func changed(book: UUID? = nil, active: UUID? = nil, order: [UUID]? = nil) -> NotebookRoutes.Page {
            .init(book: book ?? page.book, pageID: active ?? page.pageID, session: page.session,
                  order: order ?? ids, revision: page.revision)
        }
        precondition(PageSelection(displayed: changed(order: ids + one), fixedPages: false) == nil)
        precondition(PageSelection(displayed: changed(active: UUID()), fixedPages: false) == nil)
        reject(selection(one), .page(changed(book: UUID())))
        reject(selection(one), .page(changed(active: ids[2])))
        reject(selection(one), .page(changed(order: ids.reversed())))
        precondition(selection(one).finish(.move(before: UUID()), current: .page(page),
                                           fixedPages: false, admitted: true) == nil)
        let edit = writer.pages.replace(Data([42]), on: page.pageID)!
        precondition(navigation.committedLocation == nil)
        reject(selection(one), navigation.committedLocation)
        let saved = try await writer.pages.persist(edit)
        precondition(saved && navigation.committedLocation != nil)
        reject(selection(one), navigation.committedLocation)
        guard case .page(let revised)? = navigation.committedLocation else { fatalError() }
        let stale = PageSelection(displayed: revised, fixedPages: false)!
        stale.toggle(ids[1])
        writer.renewPaperSession()
        reject(stale, navigation.committedLocation)
        print("PASS cancellation, replay, fixed pages, stale ownership/order, pending save, revision and reactivation")
    }
}
