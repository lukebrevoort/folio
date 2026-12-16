import Foundation
#if STAGED_CATALOG
private typealias HostReceiver = CatalogAdapter
@MainActor private final class Interruption {
    weak var session: CatalogSession?
    var armed = false
    var changes = 0
    var holding = true
    var revoke = false
    var releases = 0

    func duringDecode() {
        if armed { session?.close() }
        if revoke { holding = false }
    }
}

@MainActor private final class TestView: CatalogTransitionView {
    let surface: CatalogAdapter.Surface
    let control: Interruption
    init(_ surface: CatalogAdapter.Surface, _ control: Interruption) {
        self.surface = surface
        self.control = control
    }
    func beginTransition() -> CatalogAdapter.Surface? { surface }
    var holdsTransition: Bool { control.holding }
    func finishTransition() { control.releases += 1 }
}

@MainActor private func route(_ session: CatalogSession, _ request: [String: Any],
                              view: TestView? = nil) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
        session.later(request, view: view) { result in
            if let result { continuation.resume(returning: result) }
            else { continuation.resume(throwing: CatalogReceiver.Refusal.stale) }
        }
    }
}
#else
import NotebookPages
private typealias HostReceiver = CatalogReceiver
#endif

// Test process only. All surface operations and supplied bytes are synthetic.
// The production receiver accepts no such JSON commands.
@main @MainActor struct Host {
    private static func send(_ message: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: message)
        FileHandle.standardOutput.write(data + Data([10]))
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let receiver: HostReceiver
        #if STAGED_CATALOG
        let interruption = Interruption()
        let session: CatalogSession
        #endif
        let check: @MainActor @Sendable (Data) throws -> Void = { data in
            if data == Data("invalid archive".utf8) { throw CatalogReceiver.Refusal.invalid }
            #if STAGED_CATALOG
            interruption.duringDecode()
            #endif
        }
        do {
            #if STAGED_CATALOG
            let app = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "com.lukebrevoort.folio.ipaddemo"
            session = CatalogSession {
                try await CatalogAdapter(bundleID: app, appData: root, blank: Data("blank".utf8),
                                         validateArchive: check, changed: { interruption.changes += 1 })
            }
            interruption.session = session
            if CommandLine.arguments.count > 3 {
                _ = try await route(session, ["op": "newPage"])
            } else {
                _ = try await route(session, ["op": "state"])
            }
            guard let opened = session.adapter else { throw CatalogReceiver.Refusal.stale }
            receiver = opened
            #else
            receiver = try await CatalogReceiver(appData: root, blank: Data("blank".utf8), validateArchive: check)
            #endif
        } catch {
            try send(["startup": false])
            return
        }
        try send(["startup": true])
        var handles: [HostReceiver.Surface] = []
        while let line = readLine() {
            do {
                let packet = Data(line.utf8)
                let q = try JSONSerialization.jsonObject(with: packet) as! [String: Any]
                let index = q["handle"] as? Int ?? handles.count - 1
                let surface = handles.indices.contains(index) ? handles[index] : nil
                let result: Any
                switch q["test"] as? String {
                #if STAGED_CATALOG
                case "changes":
                    result = interruption.changes
                case "revoke-on-decode":
                    interruption.revoke = true
                    result = interruption.releases
                case "renew":
                    interruption.holding = true
                    interruption.revoke = false
                    result = interruption.releases
                case "retire":
                    try await receiver.retireForReplacement(surface!)
                    result = handles.count - 1
                #endif
                case "attach":
                    #if STAGED_CATALOG
                    let props = q["props"] as? [String: String] ?? [
                        "notebookId": q["book"] as! String, "pageId": q["page"] as! String,
                        "visitId": q["visit"] as! String, "inkTool": "pen", "penColor": "#23272c", "penWidth": "3.35"
                    ]
                    let handle = try await receiver.prepare(CatalogAdapter.Owner(props: props))
                    #else
                    let handle = try await receiver.prepareSurface(notebook: q["book"] as! String,
                                                                    page: q["page"] as! String,
                                                                    visitID: q["visit"] as! String)
                    #endif
                    try await receiver.attached(handle, visibleStrokeCount: 0)
                    handles.append(handle)
                    result = ["handle": handles.count - 1, "archive": handle.archive.base64EncodedString(),
                              "revision": String(handle.revision)] as [String: Any]
                case "detach":
                    try await receiver.detach(surface!)
                    result = true
                case "capture":
                    let edit = try await receiver.capture(Data((q["ink"] as! String).utf8), on: surface!,
                                                          visibleStrokeCount: 1)
                    result = edit.uuidString
                case "save":
                    let revision = try await receiver.save(UUID(uuidString: q["edit"] as! String)!, on: surface!)
                    result = String(revision)
                case "unsettled":
                    #if STAGED_CATALOG
                    let reply = try await route(session, q["request"] as! [String: Any])
                    #else
                    let request = try JSONSerialization.data(withJSONObject: q["request"]!)
                    let reply = try await receiver.receive(request)
                    #endif
                    result = try JSONSerialization.jsonObject(with: reply)
                #if STAGED_CATALOG
                case "close-on-decode":
                    interruption.armed = true
                    result = true
                case "closed":
                    session.close()
                    result = true
                #endif
                default:
                    #if STAGED_CATALOG
                    let reply = try await route(session, q, view: surface.map { TestView($0, interruption) })
                    #else
                    let reply = try await receiver.receive(packet, settled: surface)
                    #endif
                    result = try JSONSerialization.jsonObject(with: reply)
                }
                try send(["value": result])
            } catch {
                try send(["refused": true])
            }
        }
    }
}
