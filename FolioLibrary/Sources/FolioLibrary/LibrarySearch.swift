import Foundation

/// A disposable index of one validated catalog snapshot. Contains no drawing data.
public struct LibrarySearch: Sendable {
    public struct Page: Hashable, Sendable {
        public let notebook: UUID
        public let id: UUID

        public init(notebook: UUID, id: UUID) {
            self.notebook = notebook
            self.id = id
        }
    }

    public enum Destination: Hashable, Sendable {
        case folder(UUID), notebook(UUID), page(Page)
    }

    /// Only send these rows across the Exact bridge. Resolve the key on the current index.
    public struct Row: Encodable, Equatable, Sendable {
        public let key: String
        public let title: String
        public let detail: String
        public let label: String
    }

    private struct Entry: Sendable {
        let row: Row
        let destination: Destination
        let title: String
        let terms: String
    }

    private let entries: [Entry]
    private let shortcuts: [Int]
    private let generation = UUID().uuidString

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Supply pins in user order and recent pages newest first. Unknown references are ignored.
    public init(snapshot: LibrarySnapshot, titles: [Page: String] = [:],
                pinned: [Page] = [], recent: [Page] = []) {
        let items = Dictionary(uniqueKeysWithValues: snapshot.items.map { ($0.id, $0) })
        let pins = Set(pinned)
        let recents = Set(recent)
        var offsets: [Page: Int] = [:]
        var rows: [Entry] = []
        let prefix = generation + "/"
        func add(_ target: Destination, _ title: String, _ detail: String, _ searchable: String) {
            let row = Row(key: prefix + String(rows.count), title: title, detail: detail,
                          label: "Open \(title), \(detail)")
            rows.append(Entry(row: row, destination: target, title: Self.fold(title),
                              terms: Self.fold(searchable)))
        }

        for item in snapshot.items {
            var ancestors: [String] = []
            var parent = item.parentID
            while let id = parent, let folder = items[id] {
                ancestors.append(folder.title)
                parent = folder.parentID
            }
            let path = ancestors.reversed().joined(separator: " / ")
            let folder = item.kind == .folder
            let kind = folder ? "Folder" : "Notebook"
            add(folder ? .folder(item.id) : .notebook(item.id), item.title,
                path.isEmpty ? kind : "\(kind) · \(path)", item.title)
            guard !folder else { continue }
            let book = path.isEmpty ? item.title : "\(path) / \(item.title)"
            for (index, id) in item.pageIDs.enumerated() {
                let page = Page(notebook: item.id, id: id)
                let number = "Page \(index + 1)"
                let custom = titles[page]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let title = custom.isEmpty ? number : custom
                let status = pins.contains(page) ? "Pinned · " : recents.contains(page) ? "Recent · " : ""
                let location = custom.isEmpty ? book : "\(number) · \(book)"
                offsets[page] = rows.count
                add(.page(page), title, status + location, title + " " + number + " " + item.title)
            }
        }
        entries = rows
        var seen = Set<Page>()
        shortcuts = (pinned + recent).compactMap { seen.insert($0).inserted ? offsets[$0] : nil }
    }

    /// Exact titles first, then prefixes, then all-term matches. Catalog order breaks ties.
    public func results(_ query: String, limit: Int = 30) -> [Row] {
        guard limit > 0 else { return [] }
        let terms = Self.fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !terms.isEmpty else { return shortcuts.prefix(limit).map { entries[$0].row } }
        let phrase = terms.joined(separator: " ")
        var exact: [Row] = [], prefixes: [Row] = [], other: [Row] = []
        for entry in entries {
            if entry.title == phrase {
                exact.append(entry.row)
                if exact.count == limit { return exact }
            } else if entry.title.hasPrefix(phrase) {
                if prefixes.count < limit { prefixes.append(entry.row) }
            } else if other.count < limit && terms.allSatisfy({ entry.terms.contains($0) }) {
                other.append(entry.row)
            }
        }
        return Array((exact + prefixes + other).prefix(limit))
    }

    public func resolve(_ key: String) -> Destination? {
        guard key.hasPrefix(generation + "/"), let index = Int(key.dropFirst(generation.count + 1)),
              entries.indices.contains(index), entries[index].row.key == key else { return nil }
        return entries[index].destination
    }
}
