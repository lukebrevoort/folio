// Test-only extension concatenated with the actual module, after the last
// production declaration. Nothing here is staged in an app.
extension FolioInkModule {
    @MainActor func drainFixtureQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        await tail?.value
    }
}
