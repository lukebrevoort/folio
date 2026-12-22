import Foundation

/// The original notebook holds the lock for the whole Library. The currently
/// active PDF writer may have a different directory. Never use that directory.
@MainActor
protocol FilingCatalog: NotebookCatalog {
    var ordinary: OriginalPageTurns { get }
}

/// Owned by WriterNavigation for one settled Library visit. This value does
/// not open notebooks or enqueue work. The writer remains the sole authority.
@MainActor
struct FilingVisit {
    typealias Organization = NotebookOrganization

    /// Capture the actual catalog and its organization together once. Neither
    /// a UI command nor the visit initializer can supply a directory.
    @MainActor
    struct Binding {
        fileprivate let catalog: any FilingCatalog
        fileprivate let organization: Organization

        init(_ catalog: any FilingCatalog) {
            self.catalog = catalog
            organization = Organization(root: catalog.ordinary.writer.paperDirectory)
        }
    }

    /// The only root spelling is an explicit empty string. A title is never
    /// a source/destination identifier. "new" alone accepts a folder name.
    struct Request {
        let edit: Organization.Edit
        let page: UUID

        init?(_ packet: [String: Any]) {
            guard packet.count == 8, let strings = packet as? [String: String],
                  strings["op"] == "fileNotebook",
                  let visit = strings["visit"].flatMap(UUID.init(uuidString:)),
                  let book = strings["book"].flatMap(UUID.init(uuidString:)),
                  let page = strings["page"].flatMap(UUID.init(uuidString:)),
                  let from = strings["folder"], from.isEmpty || UUID(uuidString: from) != nil,
                  let title = strings["title"], !title.isEmpty,
                  let value = strings["value"] else { return nil }
            let destination: Organization.Destination
            switch strings["destination"] {
            case "root" where value.isEmpty:
                destination = .root
            case "folder":
                guard let id = UUID(uuidString: value) else { return nil }
                destination = .folder(id)
            case "new" where !value.isEmpty:
                destination = .newFolder(value)
            default: return nil
            }
            self.page = page
            edit = .init(visit: visit, book: book, from: UUID(uuidString: from),
                         title: title, destination: destination)
        }
    }

    private weak var owner: WriterNavigation?
    private let organization: Organization
    private let catalog: any NotebookCatalog
    private let source: NotebookRoutes.Page
    private let snapshot: Organization.Snapshot
    var shelf: SavedShelf { snapshot.shelf }

    init(_ binding: Binding, owner: WriterNavigation, source: NotebookRoutes.Page, visit: UUID) throws {
        let catalog = binding.catalog
        guard source.valid, source == catalog.current.savedPage, owner.writer === catalog.current.writer,
              !Task.isCancelled else {
            throw Organization.Failure.stale
        }
        self.owner = owner
        organization = binding.organization
        self.catalog = catalog
        self.source = source
        snapshot = try organization.read(catalog.shelf(visit: visit))
    }

    private init(_ prior: FilingVisit, _ next: Organization.Snapshot) {
        owner = prior.owner
        organization = prior.organization
        catalog = prior.catalog
        source = prior.source
        snapshot = next
    }

    private func current() -> SavedShelf? {
        guard !Task.isCancelled, let owner, !owner.routes.needsRecovery,
              owner.writer === catalog.current.writer, owner.committedLocation == .library(shelf),
              source == catalog.current.savedPage else { return nil }
        return catalog.shelf(visit: shelf.visit)
    }

    /// An additional check, never an alternative to the current route guards.
    /// Keep the caller's original folder, including nil for root Continue.
    func permitsOpen(visit: UUID, folder: UUID?, book: UUID, page: UUID) -> Bool {
        guard let raw = current() else { return false }
        return (try? organization.permitsOpen(snapshot, current: raw, visit: visit,
                                             folder: folder, book: book, page: page)) == true
    }

    /// The owner rechecks its input fence and picker on each call. The live
    /// navigation object must itself display this exact shelf. Install the
    /// returned visit synchronously after the write, before releasing input.
    func filing(_ request: Request, admitted: @MainActor () -> Bool) throws -> FilingVisit {
        let edit = request.edit
        guard edit.visit == shelf.visit,
              shelf.allows(folder: edit.from, book: edit.book, page: request.page) else {
            throw Organization.Failure.stale
        }
        // Moving an unchanged imported title must not turn the catalog's
        // disambiguation suffix into a new user-supplied name.
        let old = shelf.items.first(where: { $0.id == edit.book })?.title
        let change = Organization.Edit(visit: edit.visit, book: edit.book, from: edit.from,
            title: edit.title == old ? nil : edit.title, destination: edit.destination)
        let next = try organization.apply(change, to: snapshot) {
            // canImport is the existing owner's idle-Library check, including
            // its private picker lock. Use it as a veto, never as authority.
            guard admitted(), !catalog.needsLibrary, owner?.canImport(visit: shelf.visit) == true else { return nil }
            return current()
        }
        return FilingVisit(self, next)
    }
}
