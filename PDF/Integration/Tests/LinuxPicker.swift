import Foundation

/// Only the host boundary changes. No actual UIKit object or drawing is
/// supplied. The normal PDF import, storage, navigation and writer run.
@MainActor
final class PDFPicker {
    typealias Background = PDFKitRenderer
    static let reader = testReader
    private(set) var attached = false
    static func prepare(_ book: PDFNotebook) throws -> Background { PDFKitRenderer(book) }
    func choose(in context: ExactModuleContext) async throws -> URL? {
        let store = context.data
        let fm = FileManager.default
        precondition(fm.fileExists(atPath: store.appendingPathComponent(".synthetic-test").path))
        if fm.fileExists(atPath: store.appendingPathComponent("cancel").path) { return nil }
        attached = !fm.fileExists(atPath: store.appendingPathComponent("replace-origin").path)
        return store.appendingPathComponent("Lecture.pdf")
    }
    func cancel() {}
}
