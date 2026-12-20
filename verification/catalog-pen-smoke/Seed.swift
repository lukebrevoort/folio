import Foundation

// A root book and a Studio book, each with two pages. Only Studio Page 2 starts blank.
@main struct Seed {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let pages = try NotebookPages(appData: root)
        let studio = try await pages.apply(.create(.folder, title: "Studio", parentID: nil)).itemID
        print(studio.uuidString)
        for parent in [nil, studio] as [UUID?] {
            let book = try await pages.apply(.create(.notebook, title: "Field notes", parentID: parent)).itemID
            print(book.uuidString)
            for y in (parent == nil ? [30, 60] : [90, 0]) {
                let ink = y == 0 ? "[]" : ##"[{"color":"#23272c","points":[[10,\##(y)],[70,\##(y)]]}]"##
                let ticket = try await pages.reserve(in: book)
                _ = try await pages.finish(ticket, initialArchive: Data(ink.utf8))
                print(ticket.pageID.uuidString)
            }
        }
    }
}
