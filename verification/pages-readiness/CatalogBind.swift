// Linux-only stand-ins for the pinned CatalogCanvas declaration appended by
// replay_bind.py. No renderer, native input, or Apple archive codec.
#if !os(Linux)
#error("Synthetic catalog probe requires Linux")
#endif
import Foundation

private let mark = Data("synthetic red triangle".utf8)
private typealias Object = [String: Any]

@MainActor private class UIView {
    var window: Int?
    var bounds: CGRect = .zero
    var isHidden = false
    init(frame: CGRect) {}
    func addSubview(_ view: UIView) {}
    func layoutSubviews() {}
    func didMoveToWindow() {}
}

private protocol PKCanvasViewDelegate: AnyObject {}
private struct PKDrawing {
    let bytes: Data
    init() { bytes = Data() }
    init(data: Data) throws {
        guard data == mark else { throw CatalogReceiver.Refusal.invalid }
        bytes = data
    }
    var strokes: [Int] { bytes.isEmpty ? [] : [1] }
    func dataRepresentation() -> Data { bytes }
}
private enum Color { case clear }
private struct UIColor { let red, green, blue, alpha: Double }
private struct PKInkingTool {
    enum Ink { case pen }
    init(_ ink: Ink, color: UIColor, width: Double) {}
}
@MainActor private final class PKCanvasView: UIView {
    enum Policy { case pencilOnly }
    enum Flex { case flexibleWidth, flexibleHeight }
    var drawing = PKDrawing()
    var drawingPolicy: Policy?
    var backgroundColor: Color?
    var tool: PKInkingTool?
    var autoresizingMask: [Flex] = []
    var isOpaque = false, isUserInteractionEnabled = false
    weak var delegate: PKCanvasViewDelegate?
}
@MainActor private final class FolioCatalogModule {
    weak var canvas: CatalogCanvas?
    var changes = 0
    lazy var session = CatalogSession {
        try await CatalogAdapter(bundleID: "com.lukebrevoort.folio.ipaddemo",
            appData: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
            blank: Data(), validateArchive: { _ in }, changed: { self.changes += 1 })
    }

    func ask(_ request: Object) async throws -> Object {
        let data: Data? = await withCheckedContinuation { continuation in
            session.later(request, view: canvas) { continuation.resume(returning: $0) }
        }
        guard let data else { throw CatalogReceiver.Refusal.stale }
        return try JSONSerialization.jsonObject(with: data) as! Object
    }
}

@main @MainActor private struct Probe {
    static func seed() async throws -> PageCreation {
        let dir = URL(fileURLWithPath: "CatalogDemo-v1", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        let pages = try NotebookPages(appData: dir)
        let id = try await pages.apply(.create(.notebook, title: "Fixture", parentID: nil)).itemID
        let ticket = try await pages.reserve(in: id)
        _ = try await pages.finish(ticket, initialArchive: mark)
        return ticket
    }

    static func main() async throws {
        let ticket = try await seed()
        let book = ticket.notebookID.uuidString, page = ticket.pageID.uuidString
        let archive = URL(fileURLWithPath: "CatalogDemo-v1/folio-library/\(book)/\(page).folio-page")
        let module = FolioCatalogModule()
        let start = try await module.ask(["op": "state"])
        let visit = (start["catalog"] as! Object)["visit"] as! String
        let proto = "folio-catalog/1"
        _ = try await module.ask(["op": "catalogState", "protocol": proto, "serial": 1,
                                  "phase": "before", "visit": visit])
        let ack = try await module.ask(["op": "catalogAction", "protocol": proto, "serial": 1,
            "fromVisit": visit, "action": "openFirstPage", "book": "", "page": "", "target": book,
            "destination": page, "folder": "", "title": "", "edit": "", "revision": "0"])
        let owner = ack["toVisit"] as! String
        precondition(visit != owner && ack["book"] as? String == book && ack["page"] as? String == page)
        let view = CatalogCanvas(module: module)
        let props = ["notebookId": book, "pageId": page, "visitId": owner, "inkTool": "pen",
                     "penColor": "#23272c", "penWidth": "3.35"]
        // A current read goes through the same serial lane as the preceding callback.
        func read() async throws -> Object {
            let result = try await module.ask(["op": "catalogState", "protocol": proto,
                                              "serial": 0, "phase": "current", "visit": owner])
            return ["state": result["state"] as! Object,
                    "page": try Data(contentsOf: archive).base64EncodedString()]
        }
        var samples: [Object] = []
        view.project(props.merging(["visitId": visit]) { _, old in old })
        samples.append(try await read())
        precondition(module.session.adapter?.current == nil)
        let paper = view.testPaper
        let size = CGRect(x: 0, y: 0, width: 180, height: 160)
        paper.bounds = size
        view.project(props)
        // Let prepare finish before probing a missing window at nonzero bounds.
        await withCheckedContinuation { barrier in
            module.session.lane.enqueue { barrier.resume() }
        }
        samples.append(try await read())
        precondition(paper.drawing.dataRepresentation() == mark && !paper.isUserInteractionEnabled)
        paper.bounds = .zero
        view.window = 1
        paper.window = 1
        view.didMoveToWindow()
        samples.append(try await read())
        paper.bounds = size
        paper.isHidden = true
        view.layoutSubviews()
        samples.append(try await read())
        paper.isHidden = false
        view.layoutSubviews()
        samples.append(try await read())
        view.layoutSubviews()
        for _ in 0..<3 { samples.append(try await read()) }
        precondition(module.changes == 1 && paper.isUserInteractionEnabled)
        let trace: Object = ["book": book, "page": page, "visit": owner, "samples": samples]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: trace))
    }
}

private extension CatalogCanvas {
    var testPaper: PKCanvasView { paper }
}
