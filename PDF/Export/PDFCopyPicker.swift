#if os(iOS)
import UIKit

/// One instance per presentation. The temporary file remains alive until
/// Files completes the copy, cancels, or dismisses this exact controller.
@MainActor
final class PDFCopyPicker: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private var pending: CheckedContinuation<Bool, Error>?
    private var picker: UIDocumentPickerViewController?

    func offer(_ file: URL, on presenter: UIViewController) async throws -> Bool {
        try Task.checkCancellation()
        let files = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
        picker = files
        files.delegate = self
        // Both delegates are weak. Keep the owner and staged file through the callback.
        defer {
            files.delegate = nil
            files.presentationController?.delegate = nil
            picker = nil
        }
        return try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            presenter.present(files, animated: true)
            files.presentationController?.delegate = self
            if files.presentingViewController == nil { finish(.failure(PDFImportError.unavailable)) }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard controller === picker else { return }
        guard urls.count == 1, urls.first?.isFileURL == true else {
            return finish(.failure(PDFImportError.unavailable))
        }
        finish(.success(true))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        if controller === picker { finish(.success(false)) }
    }

    func presentationControllerDidDismiss(_ controller: UIPresentationController) {
        if controller.presentedViewController === picker { finish(.success(false)) }
    }

    private func finish(_ result: Result<Bool, Error>) {
        let continuation = pending
        pending = nil
        continuation?.resume(with: result)
    }
}
#endif
