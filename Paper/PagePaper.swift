import Foundation

/// One writer per notebook, on the same serial path as page selection.
/// A missing file is the only legacy representation. Never repair other bytes.
@MainActor
final class PagePaper {
    enum Failure: Error { case invalidRecord, invalidChoice, stalePage }

    private weak var owner: InkNotebook?
    private var cached: (session: UUID, template: PaperTemplate)?
    private let writeError: CocoaError?

    init(notebook: InkNotebook, writeError: CocoaError? = nil) {
        owner = notebook
        self.writeError = writeError
    }

    private func url(_ page: UUID) throws -> URL {
        guard let owner else { throw Failure.stalePage }
        return owner.paperDirectory.appendingPathComponent(page.uuidString + ".folio-paper")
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
    func current() -> String {
        guard let owner, let page = owner.active, owner.contains(page) else { return "" }
        if let cached, cached.session == owner.paperSession { return cached.template.rawValue }
        cached = nil
        guard let value = try? read(page) else { return "" }
        cached = (owner.paperSession, value)
        return value.rawValue
    }

    // The host echoes the token captured by the menu, never a token looked up
    // after queueing. No suspension between validating, replacing and retiring.
    func select(_ id: String?, page: UUID, session: UUID?) throws {
        guard let owner, owner.paperSession == session, owner.active == page, owner.contains(page),
              owner.pages.snapshot(for: page) != nil else { throw Failure.stalePage }
        try owner.ensureSaved()
        guard let id, let value = PaperTemplate(rawValue: id) else { throw Failure.invalidChoice }
        cached = nil
        if try read(page) != value {
            if let writeError { throw writeError }
            try bytes(value, page).write(to: url(page), options: .atomic)
        }
        owner.renewPaperSession()
        cached = (owner.paperSession, value)
    }
}
