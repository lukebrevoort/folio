import Foundation

/// One writer per notebook, on the same serial path as page selection.
/// A missing file is the only legacy representation. Never repair other bytes.
@MainActor
final class PagePaper {
    enum Failure: Error { case invalidRecord, invalidChoice, stalePage }

    private let directory: URL
    private var cached: (page: UUID, template: PaperTemplate)?
    private let write: (Data, URL) throws -> Void

    init(directory: URL, write: @escaping (Data, URL) throws -> Void = {
        try $0.write(to: $1, options: .atomic)
    }) {
        self.directory = directory
        self.write = write
    }

    private func url(_ page: UUID) -> URL {
        directory.appendingPathComponent(page.uuidString + ".folio-paper")
    }

    private func bytes(_ template: PaperTemplate, _ page: UUID) -> Data {
        Data("folio-paper/1\n\(page.uuidString)\n\(template.rawValue)\n".utf8)
    }

    private func read(_ page: UUID) throws -> PaperTemplate {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url(page))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .blank
        }
        defer { try? handle.close() }
        // Match the entire canonical record, including version and page identity.
        guard try handle.seekToEnd() <= 80 else { throw Failure.invalidRecord }
        try handle.seek(toOffset: 0)
        guard let data = try handle.read(upToCount: 81),
              let value = PaperTemplate.allCases.first(where: { bytes($0, page) == data })
        else { throw Failure.invalidRecord }
        return value
    }

    /// Empty means unavailable. The writer can still open and edit ink.
    func current(_ page: UUID?) -> String {
        guard let page else { return "" }
        if let cached, cached.page == page { return cached.template.rawValue }
        cached = nil
        guard let value = try? read(page) else { return "" }
        cached = (page, value)
        return value.rawValue
    }

    func select(_ id: String?, page: UUID, in notebook: InkNotebook) throws {
        guard notebook.active == page, notebook.contains(page),
              notebook.pages.snapshot(for: page) != nil else { throw Failure.stalePage }
        try notebook.ensureSaved()
        guard let id, let value = PaperTemplate(rawValue: id) else { throw Failure.invalidChoice }
        // Revalidate even on a cache hit. Never replace a damaged or future record.
        cached = nil
        if try read(page) != value { try write(bytes(value, page), url(page)) }
        cached = (page, value)
    }
}
