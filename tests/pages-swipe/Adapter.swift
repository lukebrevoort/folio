import Foundation

struct Edit: PageSwipeEdit { let pageID, session: UUID }
typealias Swipe = PageSwipe<Edit>
@main @MainActor struct Fixture {
  static func main() {
    var ids = [UUID(), UUID()]
    let edit = Edit(pageID: ids[1], session: UUID())
    let size = CGSize(width: 640, height: 420)
    var paper = PaperViewport(pageID: edit.pageID, paper: size, size: size)!
    let owner = Swipe(allowCreation: true)
    var ink: Swipe.Ink = .needsCommit(edit)
    var held: Swipe.Token?
    var last: Swipe.Token?
    var failed = false
    var saved = false
    var serial = 0
    // Only the swipe policy and viewport are real. Save and creation receipts are synthetic.
    var receipt = "Page 2 draft · swipe left to request a save"
    var active = 1
    func context() -> Swipe.Context {
      .init(
        session: edit.session, pages: ids, viewport: paper, ink: ink, pencilIdle: true,
        navigationIdle: true, horizontalPanRoom: paper.frame.scale == 1 ? 0 : 640)
    }
    while let line = readLine() {
      guard let obj = try? JSONDecoder().decode([String: String].self, from: Data(line.utf8)),
        let op = obj["op"]
      else {
        print("{}")
        fflush(stdout)
        continue
      }
      let args = (obj["arg"] ?? "").split(separator: ",").map { Double($0) ?? .nan }
      var ok = true
      switch op {
      case "state": break
      case "refuse" where held != nil:
        failed = true
        _ = owner.complete(held!, committed: nil, in: context())
        held = nil
        receipt = "Save refused · no page created"
      case "retry" where failed && obj["arg"] == edit.pageID.uuidString:
        failed = false
        saved = true
        ink = .saved(edit)
        receipt = "Retry saved Page 2 · swipe again to add a page"
      case "zoom" where saved && active == 1:
        let token = paper.begin()
        paper.sample(token, scale: 2, offset: CGPoint(x: 160, y: 100))
        paper.end(token, cancelled: false)
        receipt = "2× zoom · drag to pan"
      case "fit" where saved && active == 1:
        paper.reset()
        receipt = "Fitted · swipe left to add a page"
      case "duplicate" where last != nil:
        let decision = owner.release(
          last!, at: CGPoint(x: 120, y: 210), singleDirectFinger: true, in: context())
        ok = decision == .refuse
        receipt = ok ? "Duplicate release ignored" : "Unexpected duplicate decision"
      case "swipe"
      where args.count == 5 && args.allSatisfy({ $0.isFinite }) && args[0] == Double(serial)
        && active == 1:
        let a = CGPoint(x: args[1], y: args[2])
        let b = CGPoint(x: args[3], y: args[4])
        if let token = owner.begin(at: a, singleDirectFinger: true, in: context()) {
          last = token
          switch owner.release(token, at: b, singleDirectFinger: true, in: context()) {
          case .requestCommit(let target) where target == edit:
            held = token
            ink = .blocked
            receipt = "Save held · Page 2 stays selected"
          case .requestCreation(let source, let ticket)
          where saved && source == edit.pageID && ticket == token && ids.count == 2:
            ids.append(UUID())
            active = 2
            owner.finishCreation(token, published: true)
            receipt = "Created one blank page"
          default: receipt = "No turn"
          }
        } else if paper.frame.scale > 1 {
          let token = paper.begin()
          let old = paper.frame.offset
          paper.sample(token, scale: 2, offset: CGPoint(x: old.x + a.x - b.x, y: old.y + a.y - b.y))
          paper.end(token, cancelled: false)
          receipt = "Panned · no page created"
        } else {
          receipt = "Swipe blocked · Page 2 stays selected"
        }
      default: ok = false
      }
      if op != "state" { serial += 1 }
      let state: [String: Any] = [
        "ready": true, "canvasMounted": false, "visibleStrokeCount": active == 2 ? 0 : 1,
        "error": "", "active": ids[active].uuidString,
        "pages": ids.enumerated().map {
          ["id": $0.element.uuidString, "title": "Page \($0.offset+1)"]
        },
        "tool": ["color": "#23272c", "width": 3.35, "custom": [], "recents": []] as [String: Any],
        "dirty": !saved, "failed": failed, "canUndo": false, "canRedo": false, "receipt": receipt,
        "serial": serial, "held": held != nil, "zoom": Double(paper.frame.scale),
        "panX": Double(paper.frame.offset.x), "panY": Double(paper.frame.offset.y),
        "created": ids.count - 2,
      ]
      let answer: [String: Any] =
        op == "state" ? state : ["ok": ok, "error": ok ? "" : "Outside this preview"]
      print(String(decoding: try! JSONSerialization.data(withJSONObject: answer), as: UTF8.self))
      fflush(stdout)
    }
  }
}
