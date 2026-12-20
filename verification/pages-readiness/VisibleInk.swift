import Foundation

// Disposable InkNotebook. The line codec and visit tokens belong to this probe.
@main @MainActor
struct VisibleInk {
    typealias Lines = [[Int]]
    enum Failure: Error { case unexpected }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let book = try InkNotebook(directory: root)
        let pages = book.pages
        let codec = JSONEncoder()
        if book.active == nil {
            for i in 1...12 {
                let lines: Lines = i == 11 ? [] : [[16, i * 10, 70, i * 10], [100, i * 10, 150, i * 10]]
                try await book.create(blank: codec.encode(lines))
            }
        }
        try await book.resume(blank: codec.encode(Lines()))
        let cards = book.state(saving: false)["pages"] as! [[String: String]]
        let order = cards.map { UUID(uuidString: $0["id"]!)! }
        var visit = UUID()
        while let command = readLine() {
            if let index = Int(command) {
                try book.select(order[index - 1])
                visit = UUID()
            }
            guard let id = book.active else { throw Failure.unexpected }
            let current = try await pages.open(id)
            if command == "undo" || command == "redo" || command.first == "[" {
                let edit: InkPages.Edit?
                switch command {
                case "undo": edit = pages.undo(on: id)
                case "redo": edit = pages.redo(on: id)
                default:
                    var lines = try JSONDecoder().decode(Lines.self, from: current.archive)
                    lines.append(try JSONDecoder().decode([Int].self, from: Data(command.utf8)))
                    edit = pages.replace(try codec.encode(lines), on: id)
                }
                guard let edit, try await pages.persist(edit) else { throw Failure.unexpected }
            } else if command != "read" && Int(command) == nil {
                throw Failure.unexpected
            }
            let snapshot = try await pages.open(id)
            var state = book.state(saving: false)
            state["visit"] = visit.uuidString
            state["revision"] = snapshot.revision
            state["lines"] = try JSONDecoder().decode(Lines.self, from: snapshot.archive)
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: state) + Data([10]))
        }
    }
}
