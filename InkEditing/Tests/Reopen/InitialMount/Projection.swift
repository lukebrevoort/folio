import Foundation

typealias Payload = [String: String]
typealias State = [String: Any]

func expect(_ ok: Bool, _ message: String, line: Int = #line) {
    if !ok {
        print("FAIL line \(line): \(message)")
        exit(1)
    }
}

func json(_ props: Payload) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: props, options: .sortedKeys), as: UTF8.self)
}

func fields(_ text: String) throws -> Payload {
    try JSONSerialization.jsonObject(with: Data(text.utf8)) as! Payload
}

// Hand writingState from the real store to the pinned Rust host. Inspect the
// create op sent to the presenter before later layout changes.
func projection(_ state: State, blocked: Bool) throws -> String {
    let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let task = Process(), input = Pipe(), output = Pipe()
    task.executableURL = root.appendingPathComponent("project")
    task.arguments = [root.appendingPathComponent("stage/app.contract").path, blocked ? "blocked" : "enabled"]
    task.standardInput = input
    task.standardOutput = output
    try task.run()
    try input.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: state))
    try input.fileHandleForWriting.close()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    expect(task.terminationStatus == 0, "Contract projection failed")
    let lines = String(decoding: data, as: UTF8.self).split(separator: "\n", maxSplits: 1)
    let id = Int(lines[0])!
    let batch = try JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as! State
    let ops = (batch["ops"] as! [State]).filter { $0["id"] as? Int == id && $0["op"] as? String == "create" }
    expect(ops.count == 1, "expected one native create")
    let initial = ops.first?["props"] as? State
    expect(initial?["nativeViewModuleName"] as? String == "folio-ink", "missing module name")
    guard let raw = initial?["nativeViewProps"] as? String else {
        print("FAIL no aggregate on the first Apple host create op")
        exit(1)
    }
    let props = try fields(raw), scope = state["scope"] as! Payload
    expect(props["notebookId"] == scope["book"] && props["visitId"] == scope["visit"] &&
           props["pageId"] == scope["page"] && props["pageId"] == state["active"] as? String,
           "Contract projected another book, visit or page")
    expect(props["inkTool"] == "pen" && props["penWidth"] != nil && props["penColor"] != nil,
           "missing pen projection")
    return raw
}

@MainActor extension NativeViews {
    func createNode(_ id: UInt32, _ json: String? = nil, visible: Bool = true) -> NodeView {
        let node = NodeView(id)
        activationRan = true
        create(owner: node)
        node.props["nativeViewModuleName"] = "folio-ink"
        node.props["nativeViewProps"] = json
        update(node)
        loadIfNeeded()
        if visible { show(node) }
        return node
    }

    func show(_ node: NodeView) {
        node.attached = true
        node.frame = CGRect(x: 0, y: 0, width: 820, height: 999)
        laidOut(node)
    }

    func send(_ node: NodeView, _ json: String) {
        node.props["nativeViewProps"] = json
        update(node)
    }

    func canvas(_ node: NodeView) -> PKCanvasView? {
        node.subviews.first?.subviews.first as? PKCanvasView
    }
}
