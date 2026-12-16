#if os(iOS)
import Foundation
import PencilKit
import UIKit

// This file is selected only by the direct Folio Demo allowlist. Roster
// discovery registers a factory without creating a store or opening a page.
final class FolioCatalogModule: ExactModule {
    override class var views: [String: ExactNativeFactory] {
        ["folio-ink": ExactNativeFactory(for: FolioCatalogModule.self) { module, props, events in
            CatalogInk(module: module, props: props, events: events)
        }]
    }

    @MainActor fileprivate weak var canvas: CatalogCanvas?
    @MainActor fileprivate lazy var session: CatalogSession = CatalogSession { [weak self] in
        guard let self else { throw CatalogReceiver.Refusal.stale }
        return try await CatalogAdapter(bundleID: Bundle.main.bundleIdentifier,
            appData: self.context.data, blank: PKDrawing().dataRepresentation(),
            validateArchive: { _ = try PKDrawing(data: $0) },
            changed: { [weak self] in
                guard let self, !self.session.closed else { return }
                self.context.changed("writing")
            })
    }

    override func later(_ request: [String: Any], reply: ExactReply) {
        MainActor.assumeIsolated {
            session.later(request, view: canvas) { response in
                guard let response,
                      let object = try? JSONSerialization.jsonObject(with: response) as? [String: Any]
                else { reply.fail("Couldn’t confirm the current notebook."); return }
                reply.send(object)
            }
        }
    }

    override func destroy() {
        MainActor.assumeIsolated {
            canvas?.retire()
            session.close()
        }
    }
}

let exactModule: ExactModule.Type = FolioCatalogModule.self

private final class CatalogInk: ExactNativeInstance {
    private let surface: CatalogCanvas

    init(module: FolioCatalogModule, props: [String: String], events: ExactNativeEvents) {
        surface = MainActor.assumeIsolated {
            let view = CatalogCanvas(module: module)
            view.project(props)
            return view
        }
        super.init(events: events)
    }

    override var view: ExactNativeView { surface }

    override func setProps(_ props: [String: String]) throws {
        MainActor.assumeIsolated { surface.project(props) }
    }

    override func destroy() {
        MainActor.assumeIsolated { surface.retire() }
    }
}

@MainActor private final class CatalogCanvas: UIView, PKCanvasViewDelegate, CatalogTransitionView {
    private let module: FolioCatalogModule
    private let paper = PKCanvasView(frame: .zero)
    private var requested: CatalogAdapter.Owner?
    private var binding: CatalogAdapter.Surface?
    private var lastArchive: Data?
    private var retired = false
    private var mounting = false
    private var drawing = false
    private var fenced = false
    private var captures = 0

    init(module: FolioCatalogModule) {
        self.module = module
        super.init(frame: .zero)
        paper.isUserInteractionEnabled = false
        paper.drawingPolicy = .pencilOnly
        paper.isOpaque = false
        paper.backgroundColor = .clear
        paper.tool = PKInkingTool(.pen, color: UIColor(red: 35/255, green: 39/255, blue: 44/255, alpha: 1),
                                  width: 3.35)
        paper.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(paper)
    }

    required init?(coder: NSCoder) { nil }

    func project(_ props: [String: String]) {
        guard !retired else { return }
        guard let owner = try? CatalogAdapter.Owner(props: props) else {
            requested = nil
            if binding != nil { retire() }
            return
        }
        guard binding == nil || binding?.owner == owner else { retire(); return }
        if requested == owner { return }
        requested = owner
        module.session.lane.enqueue { [weak self] in
            guard let self, !self.retired, self.requested == owner, self.binding == nil,
                  let driver = self.module.session.adapter else { return }
            do {
                let token = try await driver.prepare(owner)
                guard !self.retired, self.requested == owner, driver.current === token,
                      let mark = try? PKDrawing(data: token.archive) else {
                    try? await driver.retireForReplacement(token)
                    return
                }
                self.binding = token
                self.paper.drawing = mark
                self.lastArchive = self.paper.drawing.dataRepresentation()
                self.module.canvas = self
                self.mountIfVisible()
            } catch {
                if self.requested == owner { self.requested = nil }
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        mountIfVisible()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        mountIfVisible()
    }

    private var visible: Bool {
        !retired && window != nil && paper.window != nil && !isHidden && !paper.isHidden
            && paper.bounds.width > 0 && paper.bounds.height > 0 && module.canvas === self
    }

    private func mountIfVisible() {
        guard visible, let binding, !binding.mounted, !mounting else { return }
        mounting = true
        module.session.lane.enqueue { [weak self] in
            guard let self else { return }
            defer { self.mounting = false }
            guard self.visible, self.binding === binding, let driver = self.module.session.adapter,
                  driver.current === binding else { return }
            do {
                try await driver.attached(binding, visibleStrokeCount: self.paper.drawing.strokes.count)
                guard !self.retired, driver.current === binding else { return }
                self.paper.delegate = self
                self.paper.isUserInteractionEnabled = true
            } catch { self.retire() }
        }
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        if canvasView === paper { drawing = true }
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        guard canvasView === paper else { return }
        drawing = false
        capture()
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        if canvasView === paper && !drawing { capture() }
    }

    private func capture() {
        guard !retired, let binding, binding.mounted, let driver = module.session.adapter,
              driver.current === binding else { return }
        let bytes = paper.drawing.dataRepresentation()
        guard bytes != lastArchive else { return }
        lastArchive = bytes
        let count = paper.drawing.strokes.count
        captures += 1
        module.session.lane.enqueue { [self] in
            defer { self.captures -= 1 }
            do {
                let edit = try await driver.capture(bytes, on: binding, visibleStrokeCount: count)
                try await driver.save(edit, on: binding)
            } catch {
                // The receiver retains a failed write for Retry. Never persist it
                // to a subsequently selected notebook or a default directory.
            }
        }
    }

    // Only for a plain writer route. This supplies no tool, history, swipe or
    // cancellation grant, and never infers settlement from elapsed time.
    func beginTransition() -> CatalogAdapter.Surface? {
        guard visible, !drawing, !fenced, let binding, binding.mounted,
              module.session.adapter?.current === binding else { return nil }
        capture()
        guard captures == 0 else { return nil }
        fenced = true
        paper.isUserInteractionEnabled = false
        return binding
    }

    var holdsTransition: Bool {
        fenced && visible && !drawing && captures == 0 && binding != nil
            && module.session.adapter?.current === binding && lastArchive == paper.drawing.dataRepresentation()
    }

    func finishTransition() {
        fenced = false
        if let binding, module.session.adapter?.current === binding, !retired {
            paper.isUserInteractionEnabled = true
        } else { retire() }
    }

    func retire() {
        guard !retired else { return }
        capture()
        retired = true
        paper.isUserInteractionEnabled = false
        paper.delegate = nil
        if module.canvas === self { module.canvas = nil }
        if let binding, let driver = module.session.adapter {
            module.session.lane.enqueue {
                if driver.current === binding { try? await driver.retireForReplacement(binding) }
            }
        }
    }
}
#elseif os(macOS)
let exactModule: ExactModule.Type = ExactModule.self
#endif
