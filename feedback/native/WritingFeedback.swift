import Foundation
#if os(iOS)
import CoreHaptics
import UIKit
#endif

/// One instance per writer mount. This route owns playback exclusively.
@MainActor
final class WritingFeedback: NSObject {
    struct Command: Equatable {
        fileprivate let session: String
        fileprivate let number: Int
        fileprivate let source: UUID
        fileprivate let destination: UUID
        fileprivate let pen: Bool
    }

    private let session = UUID().uuidString
    private let path: () -> FeedbackPath
    private let pulse: () -> Void
    private var counter = 0
    private var current: Command?
    private var before: CommittedPen?
    private var awaitingMount: Command?
    private lazy var pages = PageSelectionFeedback(session: session, pulse: pulse)

    init(path: @escaping () -> FeedbackPath, pulse: @escaping () -> Void) {
        self.path = path
        self.pulse = pulse
        super.init()
    }

    #if os(iOS)
    convenience init(view: @escaping () -> UIView?, preference: @escaping () -> FeedbackPath) {
        self.init(path: {
            guard UIApplication.shared.applicationState == .active,
                  let window = view()?.window, window.isKeyWindow,
                  window.windowScene?.activationState == .foregroundActive,
                  CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return FeedbackPath() }
            return preference()
        }, pulse: { UISelectionFeedbackGenerator().selectionChanged() })
        for event in [UIApplication.willResignActiveNotification, UIScene.willDeactivateNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(deactivate(_:)), name: event, object: nil)
        }
    }

    @objc private func deactivate(_ notification: Notification) { cancel() }
    #endif

    func cancel() {
        current = nil
        before = nil
        awaitingMount = nil
        pages.cancel()
    }

    /// Call at admission, before the serialized writer can suspend. Never arm a retry.
    func admit(_ op: String?, page: UUID?, active: UUID?, mounted: Bool) -> Command? {
        guard op != "state" else { return nil }
        cancel()
        guard mounted, let page, let active,
              (op == "saveTool" && page == active) || (op == "openPage" && page != active),
              path().allowed else { return nil }
        counter += 1
        let command = Command(session: session, number: counter, source: active,
                              destination: page, pen: op == "saveTool")
        current = command
        return command
    }

    private func pen(_ notebook: InkNotebook) -> CommittedPen? {
        guard let tool = PenSettings(request: notebook.state(saving: false)["tool"]),
              let rgb = PenSettings.rgb(tool.color) else { return nil }
        return CommittedPen(rgb: rgb, width: tool.width)
    }

    /// Use the authoritative state immediately before the write, not the queued request.
    func begin(_ command: Command?, in notebook: InkNotebook) {
        guard let command, current == command else { return }
        guard command.source == notebook.active, path().allowed else { cancel(); return }
        if command.pen {
            before = pen(notebook)
        } else {
            pages.begin(command: command.number, from: command.source.uuidString,
                        to: command.destination.uuidString, path: path())
        }
    }

    func failed(_ command: Command?) {
        if let command, command == current { cancel() }
    }

    func committed(_ command: Command?, in notebook: InkNotebook, mounted: Bool) {
        guard let command, current == command else { return }
        current = nil
        let eligibility = path()
        guard notebook.active == command.destination, eligibility.allowed else { cancel(); return }
        if command.pen {
            guard mounted, let before else { return }
            self.before = nil
            let receipt = PenFeedbackReceipt(session: session, command: command.number,
                page: command.destination.uuidString, previous: before, committed: pen(notebook),
                retry: false, path: eligibility)
            if receipt.ok && receipt.outcome == "applied" && !receipt.changedField.isEmpty { pulse() }
        } else {
            awaitingMount = command
            if mounted { visible(notebook.active) }
        }
    }

    func visible(_ id: UUID?) {
        guard let command = awaitingMount else { return }
        awaitingMount = nil
        pages.finish(session: session, command: command.number, previous: command.source.uuidString,
                     committed: command.destination.uuidString, active: id?.uuidString ?? "", path: path())
    }
}
