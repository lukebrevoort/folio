import Foundation
import NotebookPages

// Test process only. All surface operations and supplied bytes are synthetic.
// The production receiver accepts no such JSON commands.
@main @MainActor struct Host {
    private static func send(_ message: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: message)
        FileHandle.standardOutput.write(data + Data([10]))
    }

    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let receiver: CatalogReceiver
        do {
            receiver = try await CatalogReceiver(appData: root, blank: Data("blank".utf8))
        } catch {
            try send(["startup": false])
            return
        }
        try send(["startup": true])
        var handles: [CatalogReceiver.Surface] = []
        while let line = readLine() {
            do {
                let packet = Data(line.utf8)
                let q = try JSONSerialization.jsonObject(with: packet) as! [String: Any]
                let index = q["handle"] as? Int ?? handles.count - 1
                let surface = handles.indices.contains(index) ? handles[index] : nil
                let result: Any
                switch q["test"] as? String {
                case "attach":
                    let handle = try await receiver.prepareSurface(notebook: q["book"] as! String,
                                                                    page: q["page"] as! String,
                                                                    visitID: q["visit"] as! String)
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
                    let request = try JSONSerialization.data(withJSONObject: q["request"]!)
                    let reply = try await receiver.receive(request)
                    result = try JSONSerialization.jsonObject(with: reply)
                default:
                    let reply = try await receiver.receive(packet, settled: surface)
                    result = try JSONSerialization.jsonObject(with: reply)
                }
                try send(["value": result])
            } catch {
                try send(["refused": true])
            }
        }
    }
}
