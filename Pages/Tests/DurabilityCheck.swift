import Foundation

@main @MainActor
struct DurabilityCheck {
    typealias Store = PageStoreBoundary

    static func main() throws {
        let phase = CommandLine.arguments[1]
        let directory = URL(fileURLWithPath: CommandLine.arguments[2])
        let rows = (1...5).map { i in
            Store.Record(id: UUID(uuidString: "00000000-0000-4000-8000-00000000000\(i)")!,
                         ink: Data([UInt8(i)]), paper: Data([UInt8(100+i)]))
        }
        let ids = rows.map(\.id)
        let moved = [ids[0], ids[2], ids[3], ids[1], ids[4]]
        let seed = Store.Seed(book: UUID(), active: ids[4], pages: rows)
        let store = try Store(directory: directory, seed: phase == "seed" ? seed : nil)
        let page = store.current!
        let lastVisit = directory.appendingPathComponent("test-session")
        let receipt = directory.appendingPathComponent("test-order")
        func check(_ ok: Bool) { precondition(ok, phase) }
        func select(_ id: UUID, from source: NotebookRoutes.Page? = nil) -> PageSelection {
            let draft = PageSelection(displayed: source ?? store.current!, fixedPages: false)!
            check(draft.toggle(id))
            return draft
        }
        func interrupt(_ operation: () throws -> Bool) throws {
            do { _ = try operation(); fatalError("fault not reached") }
            catch Store.Failure.interrupted { check(store.current == nil && store.record(ids[0]) == nil) }
        }
        func checkContents(_ order: [UUID]) {
            for row in rows { check(store.record(row.id) == (order.contains(row.id) ? row : nil)) }
            check(store.current?.order == order && store.current?.pageID == ids[4])
        }
        func copiedOrder() throws -> [UUID] {
            try JSONDecoder().decode([UUID].self, from: Data(contentsOf: receipt))
        }
        func checkCopy(_ id: UUID) {
            check(!ids.contains(id))
            check(store.record(id) == Store.Record(id: id, ink: rows[2].ink, paper: rows[2].paper))
        }
        switch phase {
        case "seed":
            do { _ = try Store(directory: directory); fatalError("second owner") }
            catch Store.Failure.locked {}
            checkContents(ids)
            check(try !store.apply(select(ids[0]), action: .trash))
            check(try !store.apply(select(ids[4]), action: .trash))
            check(try !store.apply(select(ids[0]), action: .move(before: nil)))
            let cancelled = select(ids[2])
            cancelled.cancel()
            check(try !store.apply(cancelled, action: .duplicate))
            let wrong = NotebookRoutes.Page(book: page.book, pageID: page.pageID, session: page.session,
                                            order: ids, revision: 1)
            check(try !store.apply(select(ids[1], from: wrong), action: .duplicate))
            let move = select(ids[1])
            check(try store.apply(move, action: .move(before: ids[4])))
            check(try !store.apply(move, action: .duplicate))
            check(try !store.apply(select(ids[1], from: page), action: .duplicate))
            checkContents(moved)
            try JSONEncoder().encode(store.current!.session).write(to: lastVisit)
        case "reserve":
            let old = try JSONDecoder().decode(UUID.self, from: Data(contentsOf: lastVisit))
            let stale = NotebookRoutes.Page(book: page.book, pageID: page.pageID, session: old,
                                            order: page.order, revision: page.revision)
            check(try !store.apply(select(ids[1], from: stale), action: .trash))
            checkContents(moved)
            check(page.revision == 1)
            try interrupt { try store.apply(select(ids[2]), action: .duplicate, fault: .afterReservation) }
        case "rollback":
            checkContents(moved)
            check(page.revision == 1)
            try interrupt { try store.apply(select(ids[2]), action: .duplicate, fault: .afterCommit) }
        case "copied":
            check(page.revision == 2 && page.order.count == 6)
            checkCopy(page.order[2])
            check(page.order.filter(ids.contains) == moved)
            try JSONEncoder().encode(page.order).write(to: receipt)
            let draft = select(ids[1])
            check(draft.toggle(ids[2]))
            check(try store.apply(draft, action: .trash))
            let token = store.trashGeneration!
            check(try !store.apply(select(ids[3]), action: .trash))
            check(try !store.apply(select(ids[3]), action: .duplicate))
            check(try !store.restore(token, from: page))
            check(try !store.restore(UUID(), from: store.current!))
            check(store.trashGeneration == token)
            try interrupt { try store.restore(token, from: store.current!, fault: .beforeCommit) }
        case "trashed":
            let order = try copiedOrder()
            check(page.revision == 3)
            checkContents([ids[0], order[2], ids[3], ids[4]])
            checkCopy(order[2])
            let token = store.trashGeneration!
            check(try store.restore(token, from: page))
            check(try !store.restore(token, from: store.current!))
            check(try store.apply(select(ids[1]), action: .trash))
            check(try !store.restore(token, from: store.current!))
            check(try store.restore(store.trashGeneration!, from: store.current!))
        case "restored":
            let order = try copiedOrder()
            check(page.revision == 6 && store.trashGeneration == nil)
            checkContents(order)
            checkCopy(order[2])
        default: fatalError()
        }
        print("PASS", phase)
    }
}
