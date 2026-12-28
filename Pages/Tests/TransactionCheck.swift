import Foundation
import Glibc

@main @MainActor
struct TransactionCheck {
  typealias Catalog = PDFLibrary<Bool>
  static func main() async throws {
    let mode = CommandLine.arguments[1]
    let root = URL(fileURLWithPath: CommandLine.arguments[2])
    let fault = CommandLine.arguments[3]
    if mode == "resume" {
      let writer = try InkNotebook(directory: root)
      try await writer.resume(blank: Data())
      return
    }
    RecoveryCheck.failCheckpoint = mode == "failedCheckpoint"
    let cat: Catalog
    do {
      cat = try await PDFLibrary(
        root: root, blank: Data(), reader: testReader,
        decode: { _ in }, prepare: { _ in false })
    } catch {
      if mode == "deny" {
        print("denied")
        return
      }
      throw error
    }
    if mode == "hold" || mode == "failedCheckpoint" {
      precondition(cat.needsLibrary && cat.pageOrderNeedsRecovery && !cat.canOrganizePages)
      let original = cat.ordinary.savedPage!
      let nav = try WriterNavigation(writer: cat.ordinary.writer, catalog: cat,
                                     settled: { true }, decode: { _ in })
      guard case let .library(shelf)? = nav.committedLocation else { fatalError("No recovery shelf") }
      precondition(shelf.isValid && shelf.recent == nil && shelf.recoveryBook == nil)
      precondition(shelf.positions.isEmpty && shelf.items.allSatisfy { $0.pageIDs.isEmpty })
      precondition(!nav.canFile(visit: shelf.visit) && !nav.canImport(visit: shelf.visit))
      let state = nav.state(saving: false, mounted: false, strokes: 0, swipe: false)
      precondition(state["pageRecovery"] as? Bool == true && state["inLibrary"] as? Bool == true)
      precondition((state["error"] as? String)?.contains("reopen Folio") == true)
      do {
        try await cat.open(book: original.book, page: original.pageID, admitted: { true })
        fatalError("open in recovery")
      } catch PDFImportError.unavailable {}
      do {
        try await cat.createBlank(title: "Denied", admitted: { true })
        fatalError("create in recovery")
      } catch PDFImportError.unavailable {}
      do {
        try await cat.addPDF(from: root, admitted: { true })
        fatalError("import in recovery")
      } catch PDFImportError.unavailable {}
      let draft = PageSelection(displayed: original, fixedPages: false)!
      precondition(draft.toggle(original.pageID))
      do {
        try await cat.organize(.edit(draft, .duplicate), admitted: { true })
        fatalError("organize in recovery")
      } catch PDFImportError.unavailable {}
      precondition(nav.committedLocation == .library(shelf) && cat.current.savedPage == original)
      print("held")
      return
    }
    if mode == "unpark" {
      precondition(cat.current.originalID == cat.ordinary.originalID)
      let shelf = cat.shelf(visit: UUID())
      let target = shelf.items.last!.id
      let id = shelf.positions.first(where: { $0.notebookID == target })!.pageID
      try await cat.open(book: target, page: id, admitted: { true })
      precondition(cat.current.savedPage?.order == shelf.items.last!.pageIDs)
      return
    }
    if mode == "park" {
      let target = cat.ordinary.savedPage!
      try await cat.open(book: target.book, page: target.pageID, admitted: { true })
      return
    }
    if mode == "deny" {
      precondition(cat.needsLibrary && cat.current.originalID == cat.ordinary.originalID)
      print("denied")
      return
    }
    if mode == "seed" {
      precondition(!cat.canOrganizePages)
      let unsupported = PageSelection(displayed: cat.current.savedPage!, fixedPages: false)!
      precondition(unsupported.toggle(cat.current.savedPage!.pageID))
      do {
        try await cat.organize(.edit(unsupported, .duplicate), admitted: { true })
        fatalError("ordinary notebook accepted")
      } catch PDFImportError.unavailable {}
      precondition(unsupported.selection.isEmpty)
      let original = cat.current.savedPage!
      try await cat.createBlank(title: "Fixture", admitted: { true })
      let item = cat.shelf(visit: UUID()).items.last!
      try await cat.open(book: item.id, page: item.pageIDs[0], admitted: { true })
      for i in 2...4 {
        try await cat.current.writer.create(blank: Data([UInt8(i)]))
      }
      let target = cat.current.savedPage!
      try NotebookPaper.duplicate(
        .grid,
        to: .init(
          book: target.book, pageID: target.order[1],
          session: target.session, order: target.order, revision: 0),
        in: cat.current.writer.paperDirectory)
      try await cat.open(book: original.book, page: original.pageID, admitted: { true })
      try await cat.open(book: item.id, page: target.pageID, admitted: { true })
      return
    }
    precondition(!cat.needsLibrary && cat.current.originalID != cat.ordinary.originalID)
    let writer = cat.current.writer
    let shown = cat.current.savedPage!
    precondition(cat.canOrganizePages && !cat.pageOrderNeedsRecovery)
    if mode == "refuse" {
      let draft = PageSelection(displayed: shown, fixedPages: false)!
      precondition(draft.toggle(shown.order[1]))
      writer.renewPaperSession()
      do {
        try await cat.organize(.edit(draft, .duplicate), admitted: { true })
        fatalError("stale visit accepted")
      } catch PDFImportError.unavailable {}
      let current = cat.current.savedPage!
      let pending = PageSelection(displayed: current, fixedPages: false)!
      precondition(pending.toggle(current.order[1]))
      let edit = writer.pages.replace(Data([99]), on: current.pageID)
      precondition(edit != nil && !cat.canOrganizePages)
      do {
        try await cat.organize(.edit(pending, .trash), admitted: { true })
        fatalError("dirty notebook accepted")
      } catch PDFImportError.unavailable {}
      return
    }
    if mode == "read" {
      let shelf = cat.shelf(visit: UUID())
      precondition(
        shelf.isValid && shelf.items.last!.pageIDs == shown.order && shelf.recent == shown.book)
      var values = [UInt8]()
      for id in shown.order {
        values.append(try await writer.pages.open(id).archive.first ?? 0)
      }
      print(values.map(String.init).joined(separator: ","))
      return
    }
    if mode == "append" {
      try await writer.create(blank: Data([5]))
      return
    }
    var admitted = true
    let draft = PageSelection(displayed: shown, fixedPages: false)!
    precondition(draft.toggle(shown.order[1]))
    let operation: Catalog.Operation
    switch mode {
    case "move": operation = .edit(draft, .move(before: shown.order[3]))
    case "trash": operation = .edit(draft, .trash)
    case "restore": operation = .restore(shown, writer.deleted!.generation)
    case "stale": operation = .restore(shown, UUID())
    default:
      precondition(draft.toggle(shown.order[2]))
      operation = .edit(draft, .duplicate)
    }
    do {
      cat.orderCheckpoint = { stage in
        if fault == "throw-" + stage { throw PDFImportError.unavailable }
        if stage == fault { _exit(77) }
        if fault == "cancel" && stage == "ready" { admitted = false }
      }
      try await cat.organize(operation, admitted: { admitted })
      precondition(fault == "none" && mode != "stale")
      precondition(cat.current.savedPage!.session != shown.session)
    } catch {
      if fault.hasPrefix("throw-") {
        precondition(
          cat.pageOrderNeedsRecovery && writer.active == nil && cat.current.savedPage == nil)
        do {
          try await writer.create(blank: Data())
          fatalError("new write after uncertain commit")
        } catch InkNotebookError.unsavedInk { return }
      }
      if fault == "cancel" || mode == "stale" {
        precondition(cat.current.savedPage == shown)
        return
      }
      throw error
    }
  }
}
