#if os(iOS)
import Foundation
import UIKit
import UniformTypeIdentifiers

/// Present only on the window that owns this Exact session. The system
/// copies one selection into the sandbox. Its transient URL never goes to
/// the JS bridge or the Library index.
@MainActor
final class PDFPicker: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    typealias Background = PDFKitRenderer
    static let reader = PDFReader.quartz
    static func prepare(_ book: PDFNotebook) throws -> Background { try PDFKitRenderer(book) }

    private var pending: CheckedContinuation<URL?, Error>?
    private var picker: UIDocumentPickerViewController?
    private weak var context: ExactModuleContext?
    private weak var source: UIView?
    private weak var window: UIWindow?

    // The same window can already show a replacement Exact session
    // by the time the provider responds or registration is ready to commit.
    var attached: Bool {
        guard let source, let window, context?.sessionView === source else { return false }
        return source.window === window
    }

    func choose(in context: ExactModuleContext) async throws -> URL? {
        guard pending == nil, let source = context.sessionView as? UIView,
              let window = source.window, window.windowScene?.activationState == .foregroundActive,
              let presenter = window.rootViewController, presenter.viewIfLoaded?.window === window,
              presenter.presentedViewController == nil, !presenter.isBeingDismissed else {
            throw PDFImportError.unavailable
        }
        let files = UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)
        files.allowsMultipleSelection = false
        files.delegate = self
        self.context = context
        self.source = source
        self.window = window
        picker = files
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            presenter.present(files, animated: true)
            files.presentationController?.delegate = self
            if files.presentingViewController == nil { finish(.failure(PDFImportError.unavailable)) }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard controller === picker else { return }
        guard attached, urls.count == 1,
              let file = urls.first, file.isFileURL else { return finish(.failure(PDFImportError.unavailable)) }
        finish(.success(file))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        if controller === picker { finish(.success(nil)) }
    }

    func presentationControllerDidDismiss(_ controller: UIPresentationController) {
        if controller.presentedViewController === picker { finish(.success(nil)) }
    }

    func cancel() {
        let files = picker
        finish(.success(nil))
        files?.dismiss(animated: false)
    }

    private func finish(_ result: Result<URL?, Error>) {
        let continuation = pending
        pending = nil
        picker?.delegate = nil
        picker?.presentationController?.delegate = nil
        picker = nil
        continuation?.resume(with: result)
    }
}
#endif
