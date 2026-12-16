import Foundation
import FolioLibrary
import NotebookPages

// Separate process for public catalog setup and legacy controls. The legacy
// notebook gets the synthetic app root only, never a catalog directory.
@main struct Seed {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        if args[2] == "default" {
            let notebook = try InkNotebook(directory: root)
            try await notebook.resume(blank: Data("default only".utf8))
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: notebook.state(saving: false)))
            return
        }
        let pages = try NotebookPages(appData: root)
        if args[2] == "append" {
            let ticket = try await pages.reserve(in: UUID(uuidString: args[3])!)
            _ = try await pages.finish(ticket, initialArchive: Data("neighbor".utf8))
            print(ticket.pageID.uuidString)
            return
        }
        let folder = try await pages.apply(.create(.folder, title: "Studio", parentID: nil)).itemID
        if args[2] == "pair" {
            for parent in [nil, folder] as [UUID?] {
                let id = try await pages.apply(.create(.notebook, title: "Field notes", parentID: parent)).itemID
                let ticket = try await pages.reserve(in: id)
                _ = try await pages.finish(ticket, initialArchive: Data((parent == nil ? "A" : "B").utf8))
                print(id.uuidString, ticket.pageID.uuidString)
            }
        } else {
            print(folder.uuidString)
        }
    }
}
